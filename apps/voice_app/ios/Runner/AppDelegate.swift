import AVFoundation
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var voice: VoiceChannel?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    VoiceChannel.provision()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "BaryonVoice") {
      voice = VoiceChannel(messenger: registrar.messenger())
    }
  }
}

/// Bridges the Flutter screen to the native call engine, like MainActivity.kt on Android.
///
/// Settings (server URL and device token) live in UserDefaults. For development they can be
/// provisioned over USB without typing (launch arguments; nothing is printed):
///   xcrun devicectl device process launch --device <id> ai.baryon.baryonVoice -server <ws-url> -token <token>
///
/// Android-only features answer so the screen degrades cleanly: no home-screen shortcut, no
/// self-hosted notification service, no APK updater, no long recording (yet).
final class VoiceChannel: NSObject, FlutterStreamHandler {
  private static let serverKey = "voice.server"
  private static let tokenKey = "voice.token"
  private let engine = VoiceEngine.shared

  /// Until 서버 설정 saves one: VOICE_DEFAULT_SERVER at build time, else the USB tunnel address.
  static var defaultServer: String {
    let built = (Bundle.main.object(forInfoDictionaryKey: "BaryonDefaultServer") as? String)?
      .trimmingCharacters(in: .whitespaces) ?? ""
    return built.hasPrefix("ws://") || built.hasPrefix("wss://") ? built : "ws://127.0.0.1:9093/v1/voice/call"
  }

  private static var defaults: UserDefaults { .standard }
  private var server: String { VoiceChannel.defaults.string(forKey: VoiceChannel.serverKey) ?? VoiceChannel.defaultServer }
  private var token: String { VoiceChannel.defaults.string(forKey: VoiceChannel.tokenKey) ?? "" }

  /// `-server` / `-token` launch arguments (Xcode or devicectl only) are saved like 서버 설정.
  static func provision() {
    let args = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
    if let server = args["server"] as? String, !server.isEmpty { defaults.set(server, forKey: serverKey) }
    if let token = args["token"] as? String, !token.isEmpty { defaults.set(token, forKey: tokenKey) }
  }

  init(messenger: FlutterBinaryMessenger) {
    super.init()
    FlutterMethodChannel(name: "baryon/voice", binaryMessenger: messenger).setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result)
    }
    FlutterEventChannel(name: "baryon/voice/events", binaryMessenger: messenger).setStreamHandler(self)
    askIfDebug()
  }

  /// Debug builds only: type a message as if from the input box, for demos and checks over USB
  /// (like `--es ask` on Android): devicectl/simctl launch … -ask '해외 출장비 정산 마감이 언제야?'
  private func askIfDebug() {
    #if DEBUG
    let text = (VoiceChannel.defaults.volatileDomain(forName: UserDefaults.argumentDomain)["ask"] as? String ?? "")
      .trimmingCharacters(in: .whitespaces)
    guard !text.isEmpty else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
      if !self.engine.isRunning { self.startTyped() }
      self.engine.sendText(text)
    }
    #endif
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    engine.listener = { events($0) }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    engine.listener = nil
    return nil
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "secretary":
      if token.isEmpty {
        result("{\"ok\":false,\"where\":\"app\",\"error\":{\"code\":\"no_token\",\"message\":\"기기 토큰이 없어요.\",\"retry\":\"설정에서 기기 토큰을 확인해 주세요.\"}}")
        return
      }
      let raw = (args["request"] as? String ?? "{}").data(using: .utf8) ?? Data()
      let body = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] ?? [:]
      SecretarySettings.request(callUrl: server, token: token, body: body) { result($0) }
    case "config":
      result(["server": server, "hasToken": !token.isEmpty, "inCall": engine.isRunning])
    case "save":
      if let value = args["server"] as? String, !value.isEmpty { VoiceChannel.defaults.set(value, forKey: VoiceChannel.serverKey) }
      if let value = args["token"] as? String, !value.isEmpty { VoiceChannel.defaults.set(value, forKey: VoiceChannel.tokenKey) }
      result(true)
    case "start":
      withMicrophone { granted in
        if granted { self.startCall() } else { self.engine.emit("error", ["message": "마이크 권한이 필요합니다. 설정 > 슬라임에서 마이크를 켜 주세요."]) }
        result(true)
      }
    case "stop":
      engine.stop()
      result(true)
    case "text":
      if !engine.isRunning { startTyped() }
      engine.sendText(args["text"] as? String ?? "")
      result(true)
    case "attach":
      if !engine.isRunning { startTyped() }
      engine.sendRaw(args["message"] as? String ?? "")
      result(true)
    case "dictate":
      let on = args["on"] as? Bool == true
      if on {
        withMicrophone { granted in
          guard granted else {
            self.engine.emit("error", ["message": "마이크 권한이 필요합니다. 설정 > 슬라임에서 마이크를 켜 주세요."])
            return
          }
          let wasRunning = self.engine.isRunning
          if !wasRunning { self.startTyped() }
          DispatchQueue.main.asyncAfter(deadline: .now() + (wasRunning ? 0 : 0.6)) { self.engine.dictate(true) }
        }
      } else {
        engine.dictate(false)
      }
      result(true)
    case "typing":
      engine.typing()
      result(true)
    case "mute":
      engine.setMuted(args["muted"] as? Bool == true)
      result(true)
    case "speaker":
      engine.setSpeaker(args["on"] as? Bool == true)
      result(true)
    case "callPrefs":
      var prefs: [String: Any] = ["type": "prefs"]
      prefs["earcons"] = args["earcons"] as? Bool ?? true
      prefs["voice"] = args["voice"] as? Int ?? 0
      prefs["speed"] = args["speed"] as? Double ?? 1.05
      prefs["filter"] = args["filter"] as? String ?? "strict"
      prefs["stt_model"] = args["sttModel"] as? String ?? ""
      engine.prefsJson = (try? JSONSerialization.data(withJSONObject: prefs)).flatMap { String(data: $0, encoding: .utf8) }
      result(true)
    case "keepAwake":
      UIApplication.shared.isIdleTimerDisabled = args["on"] as? Bool == true
      result(true)
    case "appInfo":
      let info = Bundle.main.infoDictionary ?? [:]
      result([
        "versionCode": Int(info["CFBundleVersion"] as? String ?? "") ?? 0,
        "versionName": info["CFBundleShortVersionString"] as? String ?? "",
      ])
    case "openUrl":
      guard let url = URL(string: args["url"] as? String ?? ""), ["http", "https"].contains(url.scheme ?? "") else {
        result(false)
        return
      }
      UIApplication.shared.open(url)
      result(true)
    // --- Android-only features: answered so the screen degrades instead of failing ---
    case "pinShortcut":
      result(false)
    case "recordStart":
      result("iPhone에서는 아직 긴 녹음을 지원하지 않아요. 입력창의 마이크(받아쓰기)를 써 주세요.")
    case "recordState":
      result(["recording": false, "seconds": 0])
    case "recordStop", "upload":
      result(true)
    case "alertsState":
      result(["on": false, "connected": false, "status": "iPhone에서는 아직 지원하지 않아요.",
              "notificationsAllowed": false, "fullScreenAllowed": false, "batteryExempt": false])
    case "alerts", "fixAlerts":
      result(false)
    case "updateDir", "installApk":
      result(FlutterMethodNotImplemented)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func startCall() {
    if token.isEmpty {
      engine.emit("error", ["message": "설정에서 기기 토큰을 넣어 주세요."])
      return
    }
    if engine.isRunning && !engine.audioCall { engine.stop("switch") }
    // stop() is asynchronous on the engine queue; start() is queued after it.
    engine.start(url: server, token: token, audio: true)
  }

  private func startTyped() {
    if token.isEmpty {
      engine.emit("error", ["message": "설정에서 기기 토큰을 넣어 주세요."])
      return
    }
    engine.start(url: server, token: token, audio: false)
  }

  private func withMicrophone(_ then: @escaping (Bool) -> Void) {
    AVAudioSession.sharedInstance().requestRecordPermission { granted in
      DispatchQueue.main.async { then(granted) }
    }
  }
}
