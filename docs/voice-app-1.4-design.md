# 슬라임 1.4.0: UX audit and design proposal

Phase 1 of the 1.4.0 upgrade (`apps/voice_app`, from 1.3.1+6). It covers an audit against Nielsen's 10 usability heuristics and a design system proposal. Phase 2 begins only after the owner approves it.

How the screens were captured: the real app was rendered in a Flutter widget test at Galaxy A34 size (1080×2340 px, 2.625 dpr, 411×891 dp) with Noto Sans KR and Material Icons. In a widget test the face shader falls back to the painted navy face, and FAB shadows render as black squares. Those two look different on the phone. The mockups are HTML that uses the real slime artwork and Pretendard.

## Current screens

![before 1](images/voice-app-1.4/before-1.png)
![before 2](images/voice-app-1.4/before-2.png)
![before 3](images/voice-app-1.4/before-3.png)

## Audit: Nielsen's 10 heuristics

| # | Heuristic | Issues found (screen) | Severity |
|---|---|---|---|
| 1 | Visibility of system status | Status appears in three small places at once: a 12 sp chip at the top right, a 96 dp face in a corner, and a mic badge (03, 04). None of them can be read at a glance while driving. The gateway and brain row uses 11 sp `labelSmall` text (02). A call shows no elapsed time. | High |
| 2 | Match with the real world | The in-app face is a navy mask face, but the launcher icon is a blue slime with a headset, so they look like two different characters (02 vs the icon). Words like "게이트웨이 · 브레인" and the raw `ws://…` server URL are developer terms (02, 07). | Med |
| 3 | User control and freedom | "대화 내역 지우기" clears history at once, with no confirmation and no undo (07). Hang-up has no undo, which is acceptable. | High |
| 4 | Consistency and standards | The call/hang-up button sits at the top left while speaker and mic sit at the bottom right, so the controls are split (03). Three different mic icons mean dictation, mute and the face badge. In a dark theme the hang-up colour is `scheme.error`, a light pink with a white icon at 1.7:1 contrast (03, 13). The call green is a fixed colour outside the theme. | High |
| 5 | Error prevention | Hang-up is a drag-anywhere FAB, so it can be hit while dragging. The 84 dp right padding saved for the FABs squeezes the input field (13). | Med |
| 6 | Recognition over recall | Tapping the face to resize it and dragging buttons are hidden gestures. "+" alone means photo/recording. Board suggestions look like list rows rather than actions (01). | Med |
| 7 | Flexibility and efficiency | There are no quick prompts on the chat empty state. Settings is one 7-section sheet with no grouping by frequency (05–07). The theme cannot follow the system light/dark setting. | Low |
| 8 | Aesthetic and minimalist design | Settings is a dense list. On the STT page each row has 5 lines of metrics (08). The connection panel repeats the same reason three times (10). Black FAB rims (shadows) are heavy in dark themes. | Med |
| 9 | Recognise, diagnose and recover from errors | When the brain is down, only a tiny coloured dot and "브레인 끊김 · 비서 응답 없음" are shown. There is no recovery action on the main screen, and "다시 확인" is buried in a sheet (09, 10). | High |
| 10 | Help and documentation | There is no help, onboarding or voice-command examples anywhere. The ear and ring meanings are not explained. | Med |
| A11y | Accessibility | **The app overrides the system font size** (`TextScaler.linear(prefs.scale)`), so a 200% Android setting is ignored (12). The in-app maximum is 160%, and at that size the input wraps (13). The connection row is about 20 dp tall (below 48 dp). The face has no TalkBack label, and state changes are not announced (no live region). | High |

What already works and should stay: the yes/no card has 52 dp buttons; every state has a sound; history persists; colours mostly come from `ColorScheme`; a light theme exists.

## Proposal

![proposal 1](images/voice-app-1.4/proposal-1.png)
![proposal 2](images/voice-app-1.4/proposal-2.png)

### Layout (driving-first: glanceable, one hand, voice first)

1. **The slime is the status.** The slime from the launcher icon sits large at the top centre. It is 184 dp when idle or when there is no history, and shrinks to 120 dp in a call (and to a 44 dp header avatar when scrolled). Under it is a single 22 sp caption: 듣고 있어요 / 생각하는 중 / 말하는 중 / 대답이 필요해요 / 지금은 답할 수 없어요. This replaces the status chip, the corner face and the badge. The details line (route, echo cancel, filtered noise) is 15 sp.
2. **A bottom dock in the thumb zone.** At rest it holds [+] [입력 + 받아쓰기] [64 dp green call]. In a call it morphs into [스피커] [72 dp red 끊기] [마이크] [입력], each with a text label. Owner rule 4 (floating controls) is kept, because the dock floats. The old drag-anywhere call button becomes an option ("통화 버튼 위치: 아래 고정 / 자유 이동").
3. **One connection pill** in the header ("연결 좋음 · B300", 13 sp, 48 dp target). When something fails it turns into a **banner that names the cause and offers an action** (다시 시도 / 자세히), and the slime droops and loses colour. Input stays available ("보내 둘 수 있어요").
4. **Board:** an "답이 필요해요" hero card with 말로/입력해서 답하기 buttons, grouped cards with status badges, "N개 더 보기", and quick-prompt chips.
5. **Settings** becomes a page with grouped cards: 슬라임 · 화면 · 소리·진동 · 듣기·통화 · 알림 · 도움말 · 고급 (server, connection, update). Theme gains "시스템 따라가기". Clearing history asks for confirmation and offers an undo SnackBar.
6. **Help:** a 3-step first-run intro (전화하기 · 말로 시키기 · 상태 읽는 법), a 도움말 page with voice command examples and a troubleshooting section, and an empty state with example chips.

### Design tokens

- **Colour** (brand: the slime-blue gradient `#8CCBFF→#2F6BF0`, navy `#1E2A4A`, headset yellow `#FFD166`):

  | role | dark | light |
  |---|---|---|
  | bg / surface / surface-2 | `#0B1226` / `#121B33` / `#1A2542` | `#F5F7FD` / `#FFFFFF` / `#EEF2FB` |
  | primary | `#5AA9FF` | `#2160E0` |
  | listening / thinking / needs answer | `#5CC7DB` / `#A78BFA` / `#FFD166` | `#0E7C8F` / `#6D4BD8` / `#8A5A00` |
  | ok / warn / error | `#3DD68C` / `#FFB547` / `#FF6B6B` | `#12805A` / `#A15C00` / `#C9302C` |

  The call button is `#1F9D5C` and hang-up is `#E5484D` in every theme, both with white 32 dp icons (3.5:1 and 3.9:1, which passes AA for non-text). All body text is ≥ 4.5:1 (text-2 on bg is 9.4:1). The existing palettes 밤하늘/숲/노을/고대비/밝게 stay. They become seed + surface overrides, and the state colours are shared.
- **Type:** Pretendard (SIL OFL 1.1, redistributable; bundle Regular/SemiBold/Bold, about 2–3 MB, or the Std subset). Line height 1.5 for Hangul, letter-spacing −1%. Scale: Display 32 · State/Title 22 · Card 18 · **Chat 17** · Body 15 · Label 13 · Caption 12 (minimum).
- **Spacing** 4-pt grid (4 · 8 · 12 · 16 · 20 · 24 · 32 · 48). **Radius:** chip 8 · input 12 · bubble/card 20 · dock/sheet 28 · full. **Elevation:** flat · tonal surface · floating dock (shadow 0 6 24 at 28%) · state glow on the slime.
- **Motion:** 120 ms tap · 200 ms state · 320 ms enter · 600 ms slime morph, easing (0.2, 0, 0, 1). Slime states: idle breathes over 4 s and blinks · listening shows a teal ring that follows the mic level · thinking shows 3 lavender dots orbiting and the eyes look up · speaking moves the mouth with the TTS level and adds a squash-stretch · needs answer tilts the head with a pulsing yellow ring · error droops and desaturates · done does a hop and a sparkle. Motion turns off when the system "remove animations" setting is on (`MediaQuery.disableAnimations`).
- **Haptics and earcons:** the existing earcons are kept and mapped one to one to states. Haptics: heard = light, needs answer = double tick, error = heavy, connect/hang-up = medium. Both can be switched off.
- **Icons:** Material **Rounded** variants already in the bundled font (no new asset), at 24 dp, or 28–32 dp in the dock.
- **Accessibility:** use the system text scale × the in-app scale (clamped 0.85–2.0), and lay out to 200% at A34 size without clipping. Every target is ≥ 48 dp. Semantics labels go on the slime ("슬라임: 듣고 있어요"), the dock buttons and the connection pill. A live region announces state changes. Tests check AA contrast.

### Phase 2 plan (after go)

One PR, `feat/voice-app-1.4-design`, at version 1.4.0+7:

1. `lib/design/` gets tokens, a ThemeData builder for each palette, and a Pretendard asset.
2. Slime stage widget, using the shader recoloured to the icon slime with the state motions.
3. Bottom dock.
4. Connection pill and banner.
5. Board, settings and help restyle.
6. System text scale.
7. Golden tests for 6 screens at 411×891 and 600×960 (plus text at 200%), using fonts loaded in the test.
8. All existing tests updated, not removed.

The README, `docs/voice-app.md` and `docs/voice-app-design.md` rules are updated. Before/after screenshots go in the PR.

### Decisions needed from the owner

1. **The drag-anywhere call button:** should the default be the fixed bottom dock (recommended, with "자유 이동" as an option), or should the draggable button stay the default?
2. **Pretendard bundled (+2–3 MB APK) or the system font (Noto Sans KR, 0 MB)?** I recommend bundling Pretendard.
3. **The face:** should the shader be redrawn as the blue headset slime from the icon (recommended), or should the navy mask face stay?

## Phase 2 as built (1.4.0+7)

The owner approved all three recommendations: the fixed bottom dock with 자유 이동 as an option, bundled Pretendard, and the face redrawn as the blue headset slime. They also said "화려하지만 심플하게": rich in motion, colour and the slime, but few elements on each screen.

- `lib/design.dart`: tokens (spacing, corners, motion), `SlimeTone` state colours, the palettes (now with 시스템), and the theme builder with the Korean type scale.
- `lib/face.dart`: the slime is painted in Dart (`SlimePainter`) instead of the GLSL shader, so it looks the same in tests and on the phone. Moods animate between poses (600 ms) and stop with reduced motion.
- The call screen: 슬라임 on stage with one state line, the bottom dock, the connection pill and banner, a welcome with example chips, and a question card that scrolls into view.
- Settings is a page; 사용법 (`lib/help_page.dart`) explains the slime, examples, the call controls and fixes.
- Pretendard 1.309 Regular and Bold (unmodified, `assets/fonts/`, licence in `Pretendard-OFL.txt`). The APK grows by about 3 MB.
- Shortcuts kept from the proposal: the 3-step first-run intro and the board's "답이 필요해요" hero card were left out to keep the screens simple; the board keeps its layout and takes the new fonts and colours.
- Goldens: `test/goldens/` at A34 size (411×891) in dark and light, a 800×1280 tablet, and 200% text. They use a 3% tolerance, because fonts rasterise slightly differently on macOS and Linux CI.

### Screens as built (Galaxy A34, 411×891 dp)

![after dark](images/voice-app-1.4/after-dark.png)
![after light](images/voice-app-1.4/after-light.png)
![board, help and 200% text](images/voice-app-1.4/after-more.png)
