package ai.baryon.baryon_voice

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ShortcutInfo
import android.content.pm.ShortcutManager
import android.graphics.drawable.Icon
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

/**
 * Bridges the Flutter screen to the native call engine.
 *
 * Settings (server URL and device token) live in SharedPreferences. For development they can
 * be provisioned over USB without typing:
 *   adb shell am start -n ai.baryon.baryon_voice/.MainActivity --es server <wss-url> --es token <token>
 */
class MainActivity : FlutterActivity() {
    private val main = Handler(Looper.getMainLooper())
    private var pendingStart: (() -> Unit)? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        provision(intent)
        publishShortcuts()
        Alerts.channels(this)
        NotifyService.startIfWanted(applicationContext)
        if (savedInstanceState == null) AppUpdate.clean(applicationContext)
        callIfAsked(intent)
        askIfDebug(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        provision(intent)
        callIfAsked(intent)
        askIfDebug(intent)
    }

    /** "슬라임에게 전화" from the home screen or the icon's long-press menu: one tap, the call starts. */
    private fun callIfAsked(intent: Intent?) {
        if (intent?.action != ACTION_CALL_SECRETARY || VoiceEngine.isRunning) return
        intent.action = Intent.ACTION_MAIN // not again on rotation
        main.postDelayed({ withPermissions { startCall() } }, 300)
    }

    /**
     * Debug builds only: type a message as if from the input box, for demos and screenshots over USB
     * (adb cannot type Korean):
     *   adb shell "am start -n ai.baryon.baryon_voice/.MainActivity --es ask '해외 출장비 정산 마감이 언제야?'"
     * Quote the whole command: adb joins the arguments and the phone's shell splits them again at spaces.
     */
    private fun askIfDebug(intent: Intent?) {
        if (applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE == 0) return
        val text = intent?.getStringExtra("ask")?.trim().orEmpty()
        if (text.isEmpty()) return
        intent?.removeExtra("ask") // not again on rotation
        main.postDelayed({
            if (!VoiceEngine.isRunning) startTyped()
            VoiceEngine.sendText(text)
        }, 600)
    }

    private fun startCall() {
        val token = prefs().getString("token", "").orEmpty()
        if (token.isBlank()) {
            VoiceEngine.emit("error", "message" to "설정에서 기기 토큰을 넣어 주세요.")
            return
        }
        if (VoiceEngine.isRunning && !VoiceEngine.audioCall) VoiceEngine.stop("switch")
        CallConnectionService.place(applicationContext, prefs().getString("server", DEFAULT_SERVER).orEmpty(), token)
    }

    private fun callShortcut(): ShortcutInfo =
        ShortcutInfo.Builder(this, "call-secretary")
            .setShortLabel(getString(R.string.call_secretary))
            .setLongLabel(getString(R.string.call_secretary))
            .setIcon(Icon.createWithResource(this, R.mipmap.ic_launcher))
            .setIntent(Intent(this, MainActivity::class.java).setAction(ACTION_CALL_SECRETARY))
            .build()

    private fun publishShortcuts() {
        try {
            getSystemService(ShortcutManager::class.java)?.dynamicShortcuts = listOf(callShortcut())
        } catch (_: Exception) {
        }
    }

    /** Ask the launcher to put a "슬라임에게 전화" icon on the home screen (the system shows a confirmation). */
    private fun pinShortcut(): Boolean {
        val manager = getSystemService(ShortcutManager::class.java) ?: return false
        if (!manager.isRequestPinShortcutSupported) return false
        return manager.requestPinShortcut(callShortcut(), null)
    }

    private fun provision(intent: Intent?) {
        val server = intent?.getStringExtra("server")
        val token = intent?.getStringExtra("token")
        if (server.isNullOrBlank() && token.isNullOrBlank()) return
        prefs().edit().apply {
            if (!server.isNullOrBlank()) putString("server", server)
            if (!token.isNullOrBlank()) putString("token", token)
        }.apply()
        restartNotifications()
    }

    /** The notification connection follows the server and token: reconnect after either changes. */
    private fun restartNotifications() {
        if (!NotifyService.enabled(this)) return
        NotifyService.stop(applicationContext)
        main.postDelayed({ NotifyService.startIfWanted(applicationContext) }, 500)
    }

    private fun alertsState(): Map<String, Any> {
        val notifications = getSystemService(android.app.NotificationManager::class.java)
        return mapOf(
            "on" to NotifyService.enabled(this),
            "connected" to NotifyService.connected,
            "status" to NotifyService.lastStatus,
            "notificationsAllowed" to notifications.areNotificationsEnabled(),
            "fullScreenAllowed" to (Build.VERSION.SDK_INT < 34 || notifications.canUseFullScreenIntent()),
            "batteryExempt" to getSystemService(android.os.PowerManager::class.java).isIgnoringBatteryOptimizations(packageName),
        )
    }

    /** Open the system screen that fixes one thing the alerts need (the owner flips the switch there). */
    @android.annotation.SuppressLint("BatteryLife") // a self-hosted push connection is the documented exception
    private fun fixAlerts(what: String) {
        val uri = android.net.Uri.parse("package:$packageName")
        val intent = when (what) {
            "notifications" -> Intent(android.provider.Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                .putExtra(android.provider.Settings.EXTRA_APP_PACKAGE, packageName)
            "fullScreen" -> if (Build.VERSION.SDK_INT >= 34) Intent(android.provider.Settings.ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT, uri) else null
            "battery" -> Intent(android.provider.Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, uri)
            else -> null
        } ?: return
        try { startActivity(intent) } catch (_: Exception) {
            startActivity(Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS, uri))
        }
    }

    private fun prefs() = getSharedPreferences("baryon_voice", Context.MODE_PRIVATE)

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        MethodChannel(messenger, "baryon/voice").setMethodCallHandler { call, result ->
            when (call.method) {
                "secretary" -> {
                    val token = prefs().getString("token", "").orEmpty()
                    if (token.isBlank()) {
                        result.success("""{"ok":false,"where":"app","error":{"code":"no_token","message":"기기 토큰이 없어요.","retry":"설정에서 기기 토큰을 확인해 주세요."}}""")
                    } else {
                        val body = org.json.JSONObject(call.argument<String>("request") ?: "{}")
                        SecretarySettings.request(prefs().getString("server", DEFAULT_SERVER).orEmpty(), token, body) {
                            main.post { result.success(it) }
                        }
                    }
                }
                "config" -> result.success(mapOf(
                    "server" to prefs().getString("server", DEFAULT_SERVER),
                    "hasToken" to !prefs().getString("token", "").isNullOrBlank(),
                    "inCall" to VoiceEngine.isRunning,
                ))
                "save" -> {
                    prefs().edit().apply {
                        call.argument<String>("server")?.takeIf { it.isNotBlank() }?.let { putString("server", it) }
                        call.argument<String>("token")?.takeIf { it.isNotBlank() }?.let { putString("token", it) }
                    }.apply()
                    restartNotifications()
                    result.success(true)
                }
                "start" -> withPermissions {
                    startCall()
                    result.success(true)
                }
                "pinShortcut" -> result.success(pinShortcut())
                "appInfo" -> result.success(AppUpdate.info(applicationContext))
                "updateDir" -> result.success(AppUpdate.dir(applicationContext).path)
                "installApk" -> {
                    val path = call.argument<String>("path").orEmpty()
                    val code = call.argument<Number>("versionCode")?.toLong() ?: 0L
                    result.success(AppUpdate.install(this, path, code))
                }
                "openUrl" -> result.success(AppUpdate.openUrl(this, call.argument<String>("url").orEmpty()))
                "alertsState" -> result.success(alertsState())
                "alerts" -> {
                    val on = call.argument<Boolean>("on") == true
                    prefs().edit().putBoolean("alerts", on).apply()
                    if (on) {
                        if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 43)
                        }
                        NotifyService.startIfWanted(applicationContext)
                    } else NotifyService.stop(applicationContext)
                    result.success(true)
                }
                "attach" -> {
                    // A photo (or a transcribed recording) with its words, as one message to the secretary.
                    if (!VoiceEngine.isRunning) startTyped()
                    VoiceEngine.sendRaw(call.argument<String>("message").orEmpty())
                    result.success(true)
                }
                "recordStart" -> {
                    if (VoiceEngine.isRunning && VoiceEngine.audioCall) {
                        result.success("통화 중에는 녹음할 수 없어요. 통화를 끊고 녹음해 주세요.")
                    } else withPermissions {
                        RecordService.start(applicationContext)
                        result.success(null)
                    }
                }
                "recordStop" -> { RecordService.stop(applicationContext); result.success(true) }
                "recordState" -> result.success(mapOf(
                    "recording" to RecordService.recording,
                    "seconds" to RecordService.seconds,
                    "lastPath" to RecordService.lastPath,
                ))
                "upload" -> {
                    val token = prefs().getString("token", "").orEmpty()
                    val path = call.argument<String>("path").orEmpty()
                    RecordService.lastPath = null
                    RecordService.upload(prefs().getString("server", DEFAULT_SERVER).orEmpty(), token, path,
                        call.argument<String>("sttModel").orEmpty())
                    result.success(true)
                }
                "fixAlerts" -> { fixAlerts(call.argument<String>("what").orEmpty()); result.success(true) }
                "typing" -> { VoiceEngine.typing(); result.success(true) }
                "callPrefs" -> {
                    VoiceEngine.prefsJson = org.json.JSONObject().put("type", "prefs")
                        .put("earcons", call.argument<Boolean>("earcons") ?: true)
                        .put("voice", call.argument<Int>("voice") ?: 0)
                        .put("speed", call.argument<Double>("speed") ?: 1.05)
                        .put("filter", call.argument<String>("filter") ?: "strict")
                        .put("stt_model", call.argument<String>("sttModel").orEmpty()).toString()
                    result.success(true)
                }
                "keepAwake" -> {
                    val on = call.argument<Boolean>("on") == true
                    if (on) window.addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    else window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    result.success(true)
                }
                "stop" -> { CallConnectionService.hangUp(applicationContext); result.success(true) }
                "text" -> {
                    // Typing works with or without a call: without one, open a text-only conversation.
                    if (!VoiceEngine.isRunning) startTyped()
                    VoiceEngine.sendText(call.argument<String>("text").orEmpty())
                    result.success(true)
                }
                "dictate" -> {
                    val on = call.argument<Boolean>("on") == true
                    if (on) withPermissions {
                        if (!VoiceEngine.isRunning) startTyped()
                        main.postDelayed({ VoiceEngine.dictate(true) }, if (VoiceEngine.isRunning) 0 else 600)
                    } else VoiceEngine.dictate(false)
                    result.success(true)
                }
                "mute" -> { VoiceEngine.setMuted(call.argument<Boolean>("muted") == true); result.success(true) }
                "speaker" -> { CallConnectionService.setSpeaker(applicationContext, call.argument<Boolean>("on") == true); result.success(true) }
                else -> result.notImplemented()
            }
        }
        EventChannel(messenger, "baryon/voice/events").setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                VoiceEngine.listener = { json -> main.post { events.success(json) } }
            }

            override fun onCancel(arguments: Any?) {
                VoiceEngine.listener = null
            }
        })
    }

    private fun startTyped() {
        val token = prefs().getString("token", "").orEmpty()
        if (token.isBlank()) {
            VoiceEngine.emit("error", "message" to "설정에서 기기 토큰을 넣어 주세요.")
            return
        }
        VoiceEngine.onEnded = null
        VoiceEngine.start(prefs().getString("server", DEFAULT_SERVER).orEmpty(), token, audio = false)
    }

    private fun withPermissions(then: () -> Unit) {
        val needed = buildList {
            add(Manifest.permission.RECORD_AUDIO)
            add(Manifest.permission.MANAGE_OWN_CALLS)
            if (Build.VERSION.SDK_INT >= 31) add(Manifest.permission.BLUETOOTH_CONNECT)
            if (Build.VERSION.SDK_INT >= 33) add(Manifest.permission.POST_NOTIFICATIONS)
        }.filter { checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }
        if (needed.isEmpty()) then() else {
            pendingStart = then
            requestPermissions(needed.toTypedArray(), 42)
        }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != 42) return
        val micGranted = checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
        if (micGranted) pendingStart?.invoke() else VoiceEngine.emit("error", "message" to "마이크 권한이 필요합니다.")
        pendingStart = null
    }

    companion object {
        // Until 서버 설정 saves one. Release: the USB tunnel (`adb reverse tcp:9093 tcp:9093`).
        // Debug: VOICE_DEFAULT_SERVER at build time, for example the tailnet gateway (see docs/voice-app.md).
        const val DEFAULT_SERVER = BuildConfig.DEFAULT_SERVER
        const val ACTION_CALL_SECRETARY = "ai.baryon.baryon_voice.CALL_SECRETARY"
    }
}
