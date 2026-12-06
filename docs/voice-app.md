# 슬라임: the Android app

슬라임 (formerly 바리온 비서, package `ai.baryon.baryon_voice`) is the app's name on the phone.
The package id did not change, so a new build installs over the old one and keeps its settings.

Call your [voice secretary](voice-secretary.md) from your phone. It is a real phone call
as far as Android is concerned, so the car's Bluetooth hands-free, steering-wheel buttons and
car display work, and you need no VPN.

```
apps/voice_app (Flutter UI + native Kotlin call engine)
   ── wss:// 16 kHz PCM + JSON events, device token ──▶ deploy/phone/gateway (WebSocket)
                                                           VAD → STT → secretary → TTS
```

Design rules: [voice-app-design.md](voice-app-design.md). Architecture in UML: [voice-architecture.md](voice-architecture.md).

## What it does

- **One-tap call:** the **슬라임에게 전화** home-screen shortcut, or the green button. The call is
  a self-managed Telecom call (`CallConnectionService`), so Android routes audio to Bluetooth and shows it
  as a call. A foreground service keeps it going with the screen off.
- **Clean audio:** the microphone uses the `VOICE_COMMUNICATION` source with the platform echo canceller,
  noise suppressor and gain control, at 16 kHz. Plain SIP calls use 8 kHz, and on speaker their echo
  made the secretary cut itself off.
- **Barge-in:** start talking and the secretary stops; the newest request wins. A `flush` event drops the
  audio the app has already buffered.
- **What is happening, on screen and by ear:**
  - The progress card shows the current step, a tick or cross per finished step, and the answer as it forms.
  - Background goal agents appear as task cards.
  - Earcons say the same without a screen: 띠링 (heard), a soft tick (working), 뚝 (stopped), 딩-동? (needs a yes or no), 도미솔 (a goal finished).
- **Typing and dictation:** type a question with or without a call. Without a call the conversation is
  text-only: `?audio=0`, nothing is synthesized. The 🎤 in the box records, the on-prem STT
  transcribes, and the text goes into the box to edit before sending.
- **Confirmations:** "응, 진행해 / 아니" buttons answer the secretary's yes/no questions. Saying it works too.
- **Speaker and route:** a speaker button. The current route (수화부, 스피커, 블루투스, 이어폰) and whether the echo canceller is on are shown.
- **Layout (1.4):** 슬라임, the blue headset slime from the icon, sits at the top and shows the state with its pose, colour and one line under it. Call, hang-up, speaker, mic and keyboard sit in a bottom dock in the thumb zone (설정 › 화면 › 통화 버튼 › 자유 이동 brings back the draggable button and face). One connection pill sits in the header and becomes a banner with 다시 시도 when something is down. History (the last 200 messages) stays on the phone.
- **Settings:** a page of grouped cards: theme (including 시스템), text size (the phone's size × the app's, up to 200%), 슬라임 on or off, steps on or off, call button position, earcons, haptics, voice 1–10, speaking speed, noise filter, transcription model, call on open, keep the screen on, home-screen shortcut, alerts, 사용법, and under 고급: clear history (asks first, can be undone), server, update and connection. All are saved on the phone. Earcons, voice, speed and the voice filter are sent to the gateway for each call (`{"type": "prefs", "earcons": true, "voice": 0, "speed": 1.05, "filter": "strict"}`).
- **Noise handling:** quiet segments, one-syllable fragments, phantom phrases and echoes never reach the secretary. The status tooltip shows how many were dropped.
- **슬라임에게 알려 주기 (Settings, top):** a short introduction of what the secretary does, then four things it keeps on the server and reads at the start of every call:
  - **나에 대해:** who you are (name, role, what you work on).
  - **이렇게 써 줘:** how you want it to work (answer length, tone, what to check first).
  - **기억:** short facts. Saying "이거 기억해 줘" in a call adds one too.
  - **두뇌:** the model for the conversation (빠르게 / 똑똑하게 / 최고) and for goal agents (기본 / 깊게 / 최고). See [voice-secretary.md](voice-secretary.md#what-it-knows-about-you-profile-memory-connections).
  - **연결 (MCP):** which of the MCP servers configured in Claude Code on the workstation it may use. Names only; their commands and credentials stay on the workstation.

  Changes apply from the next call.
- **Your voice only:** Settings → 듣기 → 주변 소리 거르기. 내 목소리만 (default) denoises each utterance and passes only a voice close to the phone, so people talking nearby are not taken as requests. 또렷한 말 passes any clear voice, and 끄기 turns the filter off. Dropped voices are counted as "주변 말소리 N건 거름".

## Server side

The gateway accepts app connections when both of these are set:

```
GATEWAY_WS_LISTEN=0.0.0.0:9093
GATEWAY_APP_TOKENS=<one or more device tokens, 24+ characters, comma-separated>
```

That is the listen address inside the container. Publish the port only on loopback and the server's
tailnet address (`-p 127.0.0.1:9093:9093 -p <server-tailnet-ip>:9093:9093`), never on all interfaces.

For a release build, put HTTPS in front of it, for example a reverse proxy with a certificate. The app then
uses `wss://<host>/v1/voice/call`. Release builds allow plain `ws://` only to `127.0.0.1`, which you reach
over USB with `adb reverse`. Debug builds also allow `ws://` to a tailnet address (below).

## Build and install

```bash
cd apps/voice_app
flutter test
flutter build apk --debug
adb install -r build/app/outputs/flutter-apk/app-debug.apk
```

Point the app at your gateway. Either open the floating gear, choose 서버 설정 and enter the server
URL and device token, or provision it over USB without typing:

```bash
adb shell am start -n ai.baryon.baryon_voice/.MainActivity \
  --es server "wss://voice.example.com/v1/voice/call" --es token "$DEVICE_TOKEN"
```

For development without any network setup:

```bash
adb reverse tcp:9093 tcp:9093   # the default server of a release build is ws://127.0.0.1:9093/v1/voice/call
```

Without USB, over a Tailscale or headscale tailnet (debug builds only):

1. Publish the gateway's app port on the server's tailnet address as well, for example
   `-p <tailnet-ip>:9093:9093` next to `-p 127.0.0.1:9093:9093`. The device token is still required.
2. Build the debug APK with the gateway as its default server, so a fresh install connects without typing
   the address (the address is read at build time and never stored in the repository):

   ```bash
   VOICE_DEFAULT_SERVER="ws://<gateway-tailnet-ip>:9093/v1/voice/call" flutter build apk --debug
   ```

   Without `VOICE_DEFAULT_SERVER` the default stays `ws://127.0.0.1:9093/v1/voice/call`. A server saved in
   서버 설정 always wins over the default. The device token is never built in; enter it in 서버 설정.
3. Or, on an installed app: Settings → server → `ws://<tailnet-ip>:9093/v1/voice/call`, or over USB once:
   `adb shell am start -n ai.baryon.baryon_voice/.MainActivity --es server ws://<tailnet-ip>:9093/v1/voice/call`.
   A debug build can also type a test message:
   `adb shell "am start -n ai.baryon.baryon_voice/.MainActivity --es ask '이번 주 수요일 오후에 비는 시간 알려줘'"`
   (quote the whole command, or the phone's shell splits the message at spaces).

Debug builds allow plain `ws://` (`android/app/src/debug/res/xml/network_security_config.xml`), because tailnet
traffic is already encrypted by WireGuard. Release builds keep `wss://` everywhere except the USB tunnel to
`127.0.0.1`. To install a new debug build without USB, serve the APK on the tailnet address
(`python3 -m http.server --bind <tailnet-ip>`) and open it in the phone's browser; it updates the installed app
in place when both are signed with the same debug key.

## Updates in the app

슬라임 can offer its own new versions. It never installs anything by itself: it checks, downloads,
verifies, and then hands the file to Android's package installer, where the person confirms.

**What happens**

1. At start, and from 설정 → **업데이트 확인**, the app reads the update manifest and compares its
   `versionCode` with the installed one.
2. If it is newer, a dialog shows the release notes and size with **업데이트**, **나중에** and
   **이 버전 건너뛰기**. A skipped version is offered again only by the settings button or when a newer
   one appears.
3. If the installed build is below `minSupportedVersionCode`, the dialog has only **업데이트** and
   cannot be dismissed. It comes back at every start until the app is updated.
4. On **업데이트** the APK is downloaded to the app's cache and checked: exact size and SHA-256 from the
   manifest (Dart, `lib/update.dart`), then the same package name, the `versionCode` the manifest named,
   newer than the installed app, and the same signing certificate as the installed app
   (`AppUpdate.kt`). Any mismatch deletes the file and installs nothing.
5. The first time, Android asks to allow installs from 슬라임 (설정 → 이 출처 허용). After that, tap
   **업데이트** again; the verified file is reused. Android's installer then asks to confirm.
6. If the manifest has `pageUrl` and no `apkUrl`, **업데이트** opens that page in the browser instead
   (a store listing or a distribution page).

**Manifest** (`update.json`, next to the APK):

```json
{
  "versionName": "1.2.0",
  "versionCode": 3,
  "minSupportedVersionCode": 2,
  "apkUrl": "slime-1.2.0-3.apk",
  "sha256": "<64 hex characters>",
  "size": 159839890,
  "releaseNotes": "무엇이 바뀌었는지",
  "publishedAt": "2026-12-06T09:00:00Z",
  "pageUrl": "https://… (optional)"
}
```

`apkUrl` may be relative to the manifest. The manifest URL is set at build time and is never written in
the repository: `flutter build apk --dart-define=UPDATE_MANIFEST_URL=<base-url>/update.json`. A build
without it hides the update feature. Release builds can fetch only `https://`; debug builds may also use
`http://` on the tailnet.

**Making a release**

```bash
# 1. bump apps/voice_app/pubspec.yaml: version: 1.2.0+3 (the number after + must grow)
# 2. build, hash and write the manifest into dist/voice-app/ (not committed)
VOICE_DEFAULT_SERVER="ws://<gateway-tailnet-ip>:9093/v1/voice/call" \
python3 scripts/release_voice_app.py --base-url "<base-url>" \
  --notes "무엇이 바뀌었는지" --min-code 2
# 3. upload the APK, then update.json, to <base-url>/ (the script prints both URLs)
```

Use the same `--base-url` for every release: it is built into the app. The phone's first
update-capable build is installed by hand (`adb install -r`, or the browser); later ones update in the app.

**Signing (decide before the first release)**

Android installs an update only when it is signed with the same key as the installed app, and the app
checks that too. Today every build is a debug build signed with the building machine's
`~/.android/debug.keystore`.

| Option | What it takes | Trade-offs |
| --- | --- | --- |
| Keep the debug key, internal use | Always build on the same machine, or copy that machine's `debug.keystore` to the other one. Nothing else changes. | Works today, and tailnet `ws://` keeps working (debug network policy). The debug key is a well-known, unprotected key, debug builds are slower and larger (~160 MB), and Play will not accept them. Fine for one owner's phones. |
| Release keystore kept off the repository | Create a keystore, keep it and its passwords in a password manager or the build machine's keychain, read them from `key.properties` (git-ignored) in `build.gradle.kts`. Release builds also need a network path: either a `wss://` gateway with a real certificate, or a release network-security config that allows the tailnet gateway's `ws://`. | Smaller, faster app, a key you control. Losing the key means users must uninstall and reinstall. Moving from the debug key to it is one manual reinstall (settings and history on the phone are lost unless re-provisioned). |
| Play Console internal testing | A developer account, an upload key (Play App Signing), up to 100 testers by e-mail. Point the manifest's `pageUrl` at the Play listing or drop the in-app APK path. | Play handles updates and signing; no hosting. Play policy forbids an app from Google Play updating itself any other way, so a Play build must ship without the APK path and `REQUEST_INSTALL_PACKAGES` (only `pageUrl`, or no manifest). Sensitive permissions (own calls, full-screen intent, special-use foreground service) need declarations in the Play Console. |
| Firebase App Distribution | A Firebase project, testers invited by e-mail, the App Tester app on the phone. | Easy tester management and release notes, no own hosting. Google account and an extra app on the phone; the in-app check would only open the tester page. |

Recommendation: keep the debug key on one build machine for now (no secret enters the repository and
nothing breaks), and move to a release keystore once there is a `wss://` gateway or more than a few
phones. Choose Play only if the app is going to people outside the company.

**Where to host `update.json` and the APK**

| Option | Reach | Trade-offs |
| --- | --- | --- |
| An always-on Mac or server on the tailnet, `python3 -m http.server --bind <tailnet-ip>` or `tailscale serve` | Phones with Tailscale on | Private, no account, no cost. A phone on mobile data with Tailscale off cannot see updates (or reach the gateway either). Plain `http` works only for debug builds; `tailscale serve` gives `https` only with MagicDNS certificates, which a headscale tailnet does not provide by default. |
| GitHub Releases of a private repository | Anyone with the link and a token | Versioned and durable, but private release assets need an authenticated request; the app does not carry a token, so this suits manual downloads more than in-app updates. A public repository works without a token but makes the APK public. |
| Cloudflare R2 (or S3) bucket with a public or custom-domain URL, or a signed URL per release | Anywhere | `https`, cheap, works on mobile data without Tailscale. The APK is reachable by whoever knows the URL; use an unguessable path, and remember the APK holds no tokens or server addresses beyond the default server. Needs an account and an upload credential kept off the repository. |

Recommendation: start on the tailnet host the gateway already runs on (nothing new to expose; updates
arrive whenever Tailscale is on). Move to an `https` bucket when phones need updates without Tailscale.

## App icon

The launcher icon is generated with [flutter_launcher_icons](https://pub.dev/packages/flutter_launcher_icons)
(a dev dependency; settings under `flutter_launcher_icons:` in `pubspec.yaml`). To apply a chosen design:

1. Copy two 1024×1024 PNGs into `apps/voice_app/assets/icon/`:
   - `slime.png`: the whole icon on its background (older launchers).
   - `slime_foreground.png`: the character only, transparent background, filling the canvas: the generator insets it 16% on each side so the adaptive
     icon mask does not crop it. It is also used as the Android 13 themed (monochrome) icon.
2. Set `adaptive_icon_background` in `pubspec.yaml` to the design's background colour.
3. Run, then rebuild the APK:

   ```bash
   cd apps/voice_app
   dart run flutter_launcher_icons   # rewrites android/app/src/main/res/mipmap-* and colors.xml
   flutter build apk --debug
   ```

Some launchers cache icons; if the old one stays, remove the home-screen icon and add it again.

## Protocol

Messages from the client:

| Message | Meaning |
| --- | --- |
| binary | PCM16LE mono 16 kHz audio |
| `{"type":"text","text":…}` | A typed message or a tapped answer |
| `{"type":"dictate","on":true\|false}` | Dictation into the input box |
| `{"type":"typing"}` | The caller is typing: mic input is not speech |
| `{"type":"hangup"}` | End the call |

Settings channel: `wss://…/v1/voice/settings`, same device token. One JSON request per message, answered with `{"id", "ok", "data" | "error"}`. The gateway relays only these to the secretary:

| `op` | Secretary call |
| --- | --- |
| `profile.get` | `GET /v1/profile` |
| `profile.put` (`about`, `usage`, `mcp`) | `PUT /v1/profile` |
| `memory.add` (`text`) | `POST /v1/memories` |
| `memory.delete` (`memory`) | `DELETE /v1/memories/{id}` |

Messages from the server:

| Message | Meaning |
| --- | --- |
| binary | PCM16LE mono 16 kHz, paced in real time (speech and earcons) |
| `heard` | What you said |
| `said` | What the secretary said |
| `agent_text` | The answer as it forms |
| `activity`, `activity_done` | Steps the secretary takes |
| `task` | Background work, including goal agents |
| `confirm` | A yes/no question |
| `flush` | Drop buffered audio (barge-in) |
| `idle` | Finished talking |
| `dictation` | Transcribed text for the input box |
| `phantom` | A dropped false transcript |

## Status

- Tested on a Galaxy A34 (Android 16) over USB (`adb reverse`).
- Verified: calls, barge-in, typing, dictation, the confirmation buttons, the speaker, the home-screen shortcut and themes.
- Not yet tested in a car over Bluetooth.
- There is no signed release build yet; build it yourself as above.
- iOS is not supported yet: the call engine is Android-only (CallKit would be the iOS equivalent).
