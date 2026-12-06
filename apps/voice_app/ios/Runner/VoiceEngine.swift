import AVFoundation
import Foundation

/// The call itself on iOS: microphone -> gateway, gateway -> speaker, over one WebSocket.
/// The same protocol as the Android engine (VoiceEngine.kt): 16 kHz mono PCM16 in 20 ms
/// frames, JSON events as text frames. The microphone runs through Apple's voice processing
/// (echo canceller, noise suppression, gain control), so the secretary's own voice coming out
/// of the speaker is not heard back as the caller.
final class VoiceEngine: NSObject, URLSessionWebSocketDelegate {
  static let shared = VoiceEngine()

  private static let rate = 16000.0
  private static let frameBytes = 640 // 20 ms of 16 kHz PCM16
  private static let levelInterval = 0.066

  /// JSON events for the Flutter screen (always called on the main queue).
  var listener: ((String) -> Void)?

  private let queue = DispatchQueue(label: "baryon.voice")
  private var session: URLSession?
  private var socket: URLSessionWebSocketTask?
  private var running = false
  private var open = false
  private(set) var audioCall = true
  private var muted = false
  private var dictating = false
  private var pending: [String] = []
  private var pingTimer: DispatchSourceTimer?
  private var levelTimer: DispatchSourceTimer?
  private var micLevel = 0.0
  private var outLevel = 0.0

  private var engine: AVAudioEngine?
  private var player: AVAudioPlayerNode?
  private var converter: AVAudioConverter?
  private var micBuffer = Data()
  private let pcm16 = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate, channels: 1, interleaved: true)!
  private let float16k = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!

  /// The caller's settings for this call (earcons, voice, speed); resent whenever they change.
  var prefsJson: String? {
    didSet { queue.async { if self.open, let json = self.prefsJson { self.socket?.send(.string(json)) { _ in } } } }
  }

  var isRunning: Bool { queue.sync { running } }

  override init() {
    super.init()
    let center = NotificationCenter.default
    center.addObserver(self, selector: #selector(routeChanged), name: AVAudioSession.routeChangeNotification, object: nil)
    center.addObserver(self, selector: #selector(interrupted(_:)), name: AVAudioSession.interruptionNotification, object: nil)
  }

  // MARK: events

  func emit(_ type: String, _ fields: [String: Any] = [:]) {
    var event = fields
    event["type"] = type
    guard let data = try? JSONSerialization.data(withJSONObject: event),
          let text = String(data: data, encoding: .utf8) else { return }
    forward(text)
  }

  private func forward(_ text: String) {
    DispatchQueue.main.async { self.listener?(text) }
  }

  // MARK: the line

  func start(url: String, token: String, audio: Bool) {
    queue.async {
      if self.running { return }
      self.running = true
      self.audioCall = audio
      self.open = false
      self.muted = false
      self.emit("state", ["state": "connecting", "audio": audio])
      let target = audio ? url : url + (url.contains("?") ? "&" : "?") + "audio=0"
      guard let address = URL(string: target), let scheme = address.scheme, scheme == "ws" || scheme == "wss" else {
        self.emit("error", ["message": "서버 주소가 맞지 않습니다."])
        self.stopLocked("failed")
        return
      }
      var request = URLRequest(url: address)
      request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
      let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
      let socket = session.webSocketTask(with: request)
      socket.maximumMessageSize = 16 * 1024 * 1024
      self.session = session
      self.socket = socket
      socket.resume()
      self.receive(socket)
    }
  }

  func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
    queue.async {
      guard webSocketTask === self.socket else { return }
      self.open = true
      self.emit("state", ["state": self.audioCall ? "connected" : "typing", "audio": self.audioCall])
      if self.audioCall { self.startAudio() }
      if let prefs = self.prefsJson { webSocketTask.send(.string(prefs)) { _ in } }
      self.pending.forEach { webSocketTask.send(.string($0)) { _ in } }
      self.pending.removeAll()
      self.startPings(webSocketTask)
    }
  }

  func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                  didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
    queue.async { if webSocketTask === self.socket { self.stopLocked("closed") } }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    guard error != nil else { return }
    queue.async {
      guard task === self.socket, self.running else { return }
      let status = (task.response as? HTTPURLResponse)?.statusCode
      let reason: String
      switch status {
      case 401: reason = "인증 토큰이 맞지 않습니다."
      case 404: reason = "서버 주소가 맞지 않습니다."
      default: reason = self.open ? "서버와 연결이 끊겼습니다." : "서버에 연결할 수 없습니다."
      }
      self.emit("error", ["message": reason])
      self.stopLocked("failed")
    }
  }

  private func receive(_ socket: URLSessionWebSocketTask) {
    socket.receive { [weak self] result in
      guard let self else { return }
      switch result {
      case .failure:
        return // didCompleteWithError reports it
      case .success(.string(let text)):
        self.onText(text)
      case .success(.data(let data)):
        self.queue.async { self.play(data) }
      @unknown default:
        break
      }
      self.queue.async { if socket === self.socket { self.receive(socket) } }
    }
  }

  private func onText(_ text: String) {
    if let data = text.data(using: .utf8),
       let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
       event["type"] as? String == "flush" {
      queue.async { self.flushPlayback() }
    }
    forward(text)
  }

  private func startPings(_ socket: URLSessionWebSocketTask) {
    let timer = DispatchSource.makeTimerSource(queue: queue)
    timer.schedule(deadline: .now() + 20, repeating: 20)
    timer.setEventHandler { socket.sendPing { _ in } }
    timer.resume()
    pingTimer = timer
  }

  /// A message from the app as JSON (a typed line, or one with a photo). Queued until the line is open.
  func sendRaw(_ json: String) {
    queue.async {
      if self.open { self.socket?.send(.string(json)) { _ in } } else { self.pending.append(json) }
    }
  }

  func sendText(_ text: String) {
    guard let data = try? JSONSerialization.data(withJSONObject: ["type": "text", "text": text]),
          let json = String(data: data, encoding: .utf8) else { return }
    sendRaw(json)
  }

  /// The caller is typing: the gateway ignores key clicks on the microphone for a moment.
  func typing() {
    queue.async { if self.open { self.socket?.send(.string("{\"type\":\"typing\"}")) { _ in } } }
  }

  func setMuted(_ on: Bool) {
    queue.async { self.muted = on }
    emit("state", ["state": on ? "muted" : "connected"])
  }

  /// Speech to text for the input box. In a voice call the microphone already streams; in a typed
  /// conversation a short recording is streamed just for this.
  func dictate(_ on: Bool) {
    queue.async {
      guard let socket = self.socket, on != self.dictating else { return }
      self.dictating = on
      socket.send(.string(on ? "{\"type\":\"dictate\",\"on\":true}" : "{\"type\":\"dictate\",\"on\":false}")) { _ in }
      if self.audioCall { return }
      if on { self.startAudio(playback: false) } else { self.stopAudio() }
    }
  }

  func stop(_ reason: String = "hangup") {
    queue.async { self.stopLocked(reason) }
  }

  private func stopLocked(_ reason: String) {
    guard running else { return }
    running = false
    open = false
    dictating = false
    pending.removeAll()
    if let socket {
      socket.send(.string("{\"type\":\"hangup\"}")) { _ in }
      socket.cancel(with: .normalClosure, reason: nil)
    }
    socket = nil
    session?.finishTasksAndInvalidate()
    session = nil
    pingTimer?.cancel(); pingTimer = nil
    stopAudio()
    emit("state", ["state": "ended", "reason": reason])
  }

  // MARK: audio

  private func startAudio(playback: Bool = true) {
    let audio = AVAudioSession.sharedInstance()
    do {
      try audio.setCategory(.playAndRecord, mode: playback ? .voiceChat : .default,
                            options: [.allowBluetooth, .allowBluetoothA2DP])
      try audio.setActive(true)
    } catch {
      emit("error", ["message": "마이크를 열 수 없습니다."])
      if playback { stopLocked("mic") }
      return
    }
    let engine = AVAudioEngine()
    let input = engine.inputNode
    var echoCanceller = false
    if playback {
      do { try input.setVoiceProcessingEnabled(true); echoCanceller = true } catch {}
      let player = AVAudioPlayerNode()
      engine.attach(player)
      engine.connect(player, to: engine.mainMixerNode, format: float16k)
      self.player = player
    }
    let inFormat = input.outputFormat(forBus: 0)
    guard inFormat.sampleRate > 0, let converter = AVAudioConverter(from: inFormat, to: pcm16) else {
      emit("error", ["message": "마이크를 열 수 없습니다."])
      if playback { stopLocked("mic") }
      return
    }
    self.converter = converter
    micBuffer.removeAll()
    input.installTap(onBus: 0, bufferSize: 1024, format: inFormat) { [weak self] buffer, _ in
      self?.captured(buffer)
    }
    do {
      engine.prepare()
      try engine.start()
    } catch {
      input.removeTap(onBus: 0)
      emit("error", ["message": "마이크를 열 수 없습니다."])
      if playback { stopLocked("mic") }
      return
    }
    self.engine = engine
    if playback {
      player?.play()
      emit("mic", ["echo_canceller": echoCanceller])
      startLevels()
      routeChanged()
    }
  }

  private func stopAudio() {
    levelTimer?.cancel(); levelTimer = nil
    if let engine {
      engine.inputNode.removeTap(onBus: 0)
      player?.stop()
      engine.stop()
    }
    engine = nil
    player = nil
    converter = nil
    micBuffer.removeAll()
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }

  /// Microphone buffer (hardware rate, float) -> 16 kHz PCM16 -> 20 ms frames on the socket.
  private func captured(_ buffer: AVAudioPCMBuffer) {
    guard let converter else { return }
    let ratio = VoiceEngine.rate / buffer.format.sampleRate
    let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 32)
    guard let out = AVAudioPCMBuffer(pcmFormat: pcm16, frameCapacity: capacity) else { return }
    var given = false
    var error: NSError?
    converter.convert(to: out, error: &error) { _, status in
      if given { status.pointee = .noDataNow; return nil }
      given = true
      status.pointee = .haveData
      return buffer
    }
    guard error == nil, out.frameLength > 0, let samples = out.int16ChannelData else { return }
    let bytes = Data(bytes: samples[0], count: Int(out.frameLength) * 2)
    queue.async { self.sendMic(bytes) }
  }

  private func sendMic(_ bytes: Data) {
    guard open, let socket, audioCall || dictating else { return }
    micBuffer.append(bytes)
    while micBuffer.count >= VoiceEngine.frameBytes {
      let frame = micBuffer.prefix(VoiceEngine.frameBytes)
      micBuffer.removeFirst(VoiceEngine.frameBytes)
      if muted && audioCall {
        socket.send(.data(Data(count: VoiceEngine.frameBytes))) { _ in }
      } else {
        micLevel = max(micLevel, VoiceEngine.rms(frame))
        socket.send(.data(Data(frame))) { _ in }
      }
    }
  }

  private func play(_ data: Data) {
    guard let player, audioCall, data.count >= 2 else { return }
    let count = data.count / 2
    guard let buffer = AVAudioPCMBuffer(pcmFormat: float16k, frameCapacity: AVAudioFrameCount(count)),
          let channel = buffer.floatChannelData?[0] else { return }
    buffer.frameLength = AVAudioFrameCount(count)
    data.withUnsafeBytes { raw in
      let samples = raw.bindMemory(to: Int16.self)
      for i in 0..<count { channel[i] = Float(Int16(littleEndian: samples[i])) / 32768.0 }
    }
    let level = VoiceEngine.rms(data)
    player.scheduleBuffer(buffer, completionCallbackType: .dataRendered) { [weak self] _ in
      guard let self else { return }
      self.queue.async { self.outLevel = max(self.outLevel, level) }
    }
  }

  private func flushPlayback() {
    guard let player else { return }
    player.stop()
    player.play()
  }

  /// The face's mouth and ears: the loudest level of the last ~70 ms, sent to the screen.
  private func startLevels() {
    var quiet = false
    let timer = DispatchSource.makeTimerSource(queue: queue)
    timer.schedule(deadline: .now() + VoiceEngine.levelInterval, repeating: VoiceEngine.levelInterval)
    timer.setEventHandler { [weak self] in
      guard let self else { return }
      let mic = self.micLevel, out = self.outLevel
      self.micLevel = 0; self.outLevel = 0
      let silent = mic < 0.002 && out < 0.002
      if silent && quiet { return }
      quiet = silent
      self.emit("level", ["mic": mic, "out": out])
    }
    timer.resume()
    levelTimer = timer
  }

  /// Root mean square of 16-bit little-endian PCM, 0..1.
  private static func rms(_ pcm: Data) -> Double {
    let count = pcm.count / 2
    guard count > 0 else { return 0 }
    var sum = 0.0
    pcm.withUnsafeBytes { raw in
      let samples = raw.bindMemory(to: Int16.self)
      for i in 0..<count { let v = Double(Int16(littleEndian: samples[i])); sum += v * v }
    }
    return (sum / Double(count)).squareRoot() / 32768.0
  }

  // MARK: route

  /// Speaker on, or back to the best private route (Bluetooth, a headset, then the earpiece).
  func setSpeaker(_ on: Bool) {
    try? AVAudioSession.sharedInstance().overrideOutputAudioPort(on ? .speaker : .none)
    routeChanged()
  }

  @objc private func routeChanged() {
    let audio = AVAudioSession.sharedInstance()
    let name: String
    switch audio.currentRoute.outputs.first?.portType {
    case .builtInSpeaker?: name = "speaker"
    case .bluetoothHFP?, .bluetoothA2DP?, .bluetoothLE?, .carAudio?: name = "bluetooth"
    case .headphones?, .usbAudio?: name = "wired"
    case .airPlay?: name = "streaming"
    default: name = "earpiece"
    }
    var available = ["earpiece", "speaker"]
    for port in audio.availableInputs ?? [] {
      switch port.portType {
      case .bluetoothHFP, .carAudio: if !available.contains("bluetooth") { available.append("bluetooth") }
      case .headsetMic, .usbAudio: if !available.contains("wired") { available.append("wired") }
      default: break
      }
    }
    queue.async {
      guard self.running, self.audioCall else { return }
      self.emit("routes", ["available": available])
      self.emit("route", ["route": name])
    }
  }

  /// A real phone call or Siri takes the audio: the secretary call ends rather than going silent.
  @objc private func interrupted(_ note: Notification) {
    guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
          AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
    queue.async { if self.running && self.audioCall { self.stopLocked("interrupted") } }
  }
}

/// The "슬라임에게 알려 주기" screen talks to the secretary through the gateway's settings channel
/// (/v1/voice/settings, same device token as calls): one short WebSocket per request.
enum SecretarySettings {
  static func settingsUrl(_ callUrl: String) -> String {
    var base = callUrl.components(separatedBy: "?")[0]
    if base.hasSuffix("/v1/voice/call") { base.removeLast("/v1/voice/call".count) }
    return base + "/v1/voice/settings"
  }

  static func request(callUrl: String, token: String, body: [String: Any], done: @escaping (String) -> Void) {
    var answered = false
    let lock = NSLock()
    func answer(_ text: String) {
      lock.lock(); defer { lock.unlock() }
      if answered { return }
      answered = true
      DispatchQueue.main.async { done(text) }
    }
    func failure(_ status: Int?) -> String {
      let error: [String: String] = status == 401
        ? ["code": "forbidden", "message": "기기 토큰이 맞지 않아요.", "retry": "설정에서 기기 토큰을 확인해 주세요."]
        : ["code": "unavailable", "message": "서버에 연결할 수 없어요.", "retry": "잠시 후 다시 시도해 주세요."]
      // "where": "app" — the phone never reached the gateway (the connection indicator tells these apart).
      let json = try? JSONSerialization.data(withJSONObject: ["ok": false, "where": "app", "error": error])
      return json.flatMap { String(data: $0, encoding: .utf8) } ?? "{\"ok\":false,\"where\":\"app\"}"
    }
    guard let url = URL(string: settingsUrl(callUrl)) else { answer(failure(nil)); return }
    var request = URLRequest(url: url, timeoutInterval: 10)
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    let session = URLSession(configuration: .ephemeral)
    let socket = session.webSocketTask(with: request)
    socket.resume()
    var message = body
    message["id"] = 1
    let text = (try? JSONSerialization.data(withJSONObject: message)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    socket.send(.string(text)) { error in
      if error != nil { answer(failure((socket.response as? HTTPURLResponse)?.statusCode)) }
    }
    socket.receive { result in
      switch result {
      case .success(.string(let reply)): answer(reply)
      case .success(.data(let data)): answer(String(data: data, encoding: .utf8) ?? failure(nil))
      default: answer(failure((socket.response as? HTTPURLResponse)?.statusCode))
      }
      socket.cancel(with: .normalClosure, reason: nil)
      session.finishTasksAndInvalidate()
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + 20) {
      answer(failure(nil))
      socket.cancel(with: .goingAway, reason: nil)
      session.finishTasksAndInvalidate()
    }
  }
}
