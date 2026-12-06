# 바리온 비서 app: UX guidelines

These are the rules the app follows. They come from the owner's own requests, made by voice on
real calls and recorded during a debugging session. Keep them when you change the app or build
the next version.

## The situation the app is for

The owner is often driving or has their hands full. The phone is mounted or in a pocket. The
app must work **without looking at it**, and be readable **at a glance** when they do look.

## Rules

1. **The conversation is the screen.** The chat list takes all the space that is left. Nothing
   permanent sits above or below it except a one-line top bar and the input field. *(Requested on a call:
   "채팅의 영역이 가장 크게".)*
2. **슬라임 is the status (1.4).** The blue headset slime from the launcher icon sits at the top centre, 128 dp in a
   call, with one 22 sp line under it ("듣고 있어요", "생각하는 중", "말하는 중", "대답이 필요해요") and a 15 sp
   details line (audio route, echo canceller). Outside a call it is a compact 64 dp row so the chat keeps the
   space. Each state has its own pose and colour (listening teal, thinking lavender, question yellow, error
   grey and drooping), and a mic badge names the mic state with an icon. The line is a live region for
   TalkBack. On a short screen (under 640 dp) the stage stays compact. *(Earlier rule: a small chip at the top
   right, requested as "오른쪽으로 좀 빼서"; the chip remains in 자유 이동 mode.)*
3. **Show that it is listening.** While the line is open and the secretary is not talking, an ear
   icon pulses. It moves more while the VAD hears speech. The animation stops when it is not
   listening, to save battery. *(Requested: "듣고 있다는 표시를 … 귀로 계속 움직이게".)*
4. **Call controls float in the bottom dock (1.4).** A rounded dock floats above the tabs, in the thumb zone. At
   rest: + · input with dictation · a green call button (send while there is text). In a call: speaker ·
   a 72 dp red 끊기 · mic · keyboard, each with a label and at least 48 dp. Call is `#1F9D5C` and hang-up
   `#E5484D` in every theme. The drag-anywhere call button and face are kept as an option (설정 › 화면 ›
   통화 버튼 › 자유 이동). *(Requested: "하단에 있는 통화하는 것들은 플로팅으로"; the owner chose the fixed dock
   as the default for 1.4.)*
5. **Every state has a sound.** The same states are audible without a screen:
   띠링 (heard), a soft tick (working), 뚝 (stopped), 딩-동? (needs a yes or no), 도미솔 (a background goal finished)
   and a low buzz (error). Sounds stay short (under 0.5 s) and quiet, so they never trigger barge-in or STT.
6. **Work shows inside the conversation.** While the secretary works, an outlined bubble at the end of the chat
   lists its steps and the answer as it forms. It disappears when the answer is complete. Background goals are
   chips in the top bar.
7. **Answers are one tap.** A yes/no question is a card at the end of the chat with large 응 / 아니 buttons,
   at least 52 dp tall. Saying the answer works too.
8. **History stays.** The last 200 messages are kept on the phone, with a timestamp after a 10-minute gap.
   They can be cleared in settings.
9. **Colours come from the theme.** Use only `ColorScheme` roles (`primaryContainer`,
   `surfaceContainerHigh`, `tertiaryContainer`, `error`, …) and the state colours in `SlimeTone`
   (`lib/design.dart`), never fixed colours in widgets. Tokens (spacing, corners, motion) also live in
   `lib/design.dart`. A light theme must look
   right with no dark leftovers. *(Reported: "밝게 바꿔놓으면 칼라 색깔이 안 맞는 부분".)*
10. **Settings are generous.** The owner asked for many settings ("더 많은 설정"). Settings is a full page of
    grouped cards (1.4):
    - **화면:** theme (시스템 follows the phone's light/dark), text size, 슬라임, show steps, call button position
    - **소리·진동:** earcons, haptics, voice (1–10), speaking speed
    - **듣기:** noise filter, transcription model
    - **통화:** call on open, keep the screen on, home-screen shortcut
    - **알림**, **도움말** (사용법 page), **고급:** clear history (asks first, can be undone), server, update, connection

    Settings that matter to the gateway (earcons, voice, speed) are sent at the start of a call and whenever
    they change.
11. **Noise is not a request.** Sounds that are too quiet, one-syllable fragments when no question is open,
    phantom phrases and echoes are dropped before they reach the secretary. The status tooltip counts them.
    Never interrupt the secretary or start a turn on them.
12. **Readable for everyone (1.4).** Text is Pretendard (bundled, SIL OFL 1.1). The phone's text size is
    respected and multiplied by the in-app size, capped at 200%; every screen lays out at 200% on a Galaxy A34
    without clipping. Motion stops when the system "remove animations" setting is on.
13. **Problems name the cause and offer a fix (1.4).** One connection pill in the header ("연결 좋음 · B300").
    When the gateway or the brain is down it becomes a banner that says which one and why, with 다시 시도.
14. **Hands-free start.** The **비서에게 전화** home-screen shortcut starts a call in one tap. "앱을 열면 바로
    전화" does it on launch, for a phone mounted in the car.

## Checklist for a change

- [ ] Does it still work with the screen off, using sounds alone?
- [ ] Is the chat list still the largest element?
- [ ] Does it look right in the 밝게 theme and at 200% text size?
- [ ] Are new colours taken from `ColorScheme` or `SlimeTone`?
- [ ] Is there a widget test (`apps/voice_app/test/widget_test.dart`)?
- [ ] Are the goldens updated (`flutter test --update-goldens test/goldens`) and the diff looked at?

## Room for what comes next

A short-command offline mode (on-device Gemma E2B) is planned as a separate change. The design leaves room for
it: the connection pill can show a third state ("오프라인 · 짧은 명령"), and the slime's error pose is reserved for
real failures, so offline should use the idle pose with a muted tint rather than the error pose.
