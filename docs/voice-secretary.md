# Voice secretary

A hands-free, eyes-free assistant you talk to. It explains things in a few spoken
sentences and takes spoken commands. The goal is that you can direct work, coding
included, while driving.

It is built on the [live conversation](voice.md#live-conversation) pipeline:
on-prem speech-to-text, sentence-by-sentence speech synthesis and barge-in. The
document Q&A model is replaced by an agent session that has your tools.

```
🎙 you ─▶ STT ─▶ Baryon AX API /v1/assistant (owner only, audited by metadata)
                       │
                       ▼
           apps/secretary on your workstation
           one long-lived Claude Agent SDK session per conversation
           ├─ runs without asking:      PR/CI status, git history, mail and calendar search,
           │                            to-dos, DureClaw fleet presence and results, knowledge base
           ├─ asks "…할까요?" first:     DureClaw coding tasks, browser tasks, new to-dos,
           │                            sending mail, calendar changes, file edits, other commands
           └─ never runs:               rm -rf, force push, reset --hard, curl | sh, …
                       │
                       ▼
   spoken back: a filler while tools run ("깃허브를 확인하고 있어요"), then the answer
```

## What it does

| Say | What happens |
| --- | --- |
| "열린 PR이랑 CI 상태 알려줘" | Runs `gh pr list` and `gh run list` and says the outcome in two or three sentences. |
| "우선순위 높은 할 일 세 개" | Reads the to-do list and names the top three, then asks "더 들으실래요?". |
| "오늘 메일 중에 답해야 할 거 있어?" | Searches mail and summarizes without reading whole messages aloud. |
| "플릿에 누가 붙어 있어?" | Calls DureClaw `get_presence` and says which nodes can code. |
| "로그인 버그 고치라고 빌더한테 맡겨" | Picks a coding node and asks "builder@…에게 이 작업을 보낼까요?". After you say "응", it dispatches a task with the repository, goal and done criteria. |
| "그 작업 결과 어때?" | Reads the DureClaw mailbox and reports the result. |
| "아이디어인데, …" | Restates the idea briefly and offers to save it as a to-do. |
| "멈춰" / start speaking | Stops talking and cancels the current step. |

## Goal agents: parallel background work

The secretary is the **resident agent**: it stays up between calls and keeps the list of
goals. Long work goes to **goal agents**, which work on their own while the conversation goes on:

```
"로그인 버그 고쳐서 테스트 통과시켜 줘" → start_goal (spoken yes) → goal agent #1 ─┐
"문서 오타도 정리해 줘"               → start_goal               → goal agent #2 ─┤ in parallel (SECRETARY_MAX_GOALS, default 3)
"지금 뭐 하고 있어?"                  → list_goals                                 │
                       ◀── "목표 '로그인 버그' 작업이 끝났어요. …" (spoken as soon as the line is free)
```

- **Isolated branches:** each goal gets its own git worktree and branch (`goal/<id>-<slug>`), next to the repository in `.baryon-goals/`. Parallel agents never touch each other's files or your checkout.
- **Goal-driven:** the agent gets the goal and the "done when" criteria. It plans, makes changes, checks them against the criteria and commits to its branch. Its last message is a 2–3 sentence spoken report.
- **Confined:** a goal starts only when a supported OS sandbox runtime is available. The current adapter is Claude Code's native sandbox, selected with `SECRETARY_SANDBOX_BACKEND=claude-code`; set `SECRETARY_SANDBOX_NATIVE_LIMITS=1` only after the installed runtime is verified to enforce its resource limits. Otherwise the goal is returned as `unavailable` and no agent process starts—there is no host-process fallback. It receives only the worktree (and Git metadata needed for a local commit), approved developer commands (`git`, language/test/package tools), package-registry egress, a 20-minute wall-clock limit, 2 GiB memory contract, and 1 MB output/SDK-buffer limit. File edits outside the worktree are refused. A goal agent never pushes, opens a PR or sends anything. When the report says "push 필요", ask the secretary, which publishes with a spoken confirmation as usual.
- **Questions:** when a goal agent is stuck it calls `ask_user` and its status becomes `needs_input`. The secretary asks you as soon as the line is free, and your answer goes back through `answer_goal`.
- **Resident:** goals are stored in `SECRETARY_STATE_DIR` (default `~/.baryon-secretary/goals.json`). After a restart, unfinished goals show as `interrupted`, and their branches and worktrees are kept. `GET /v1/goals` lists them, and the app shows each one as a background task card.

A real run started two goals on a test repository at once ("fix add", "make average handle an empty list"):

- Both finished in about 25 s, for about $0.24 each.
- Each fixed the right function and committed on its own branch. The main checkout was unchanged.
- Neither could run pytest in the sandbox: pytest was not installed, and the attempt to install it failed. Both said so in their reports and checked the test functions directly instead.

## What it knows about you: profile, memory, connections

`secretary/profile.py` keeps a profile in `SECRETARY_STATE_DIR/profile.json` (mode 600, on the workstation):

- `about` (나에 대해) and `usage` (이렇게 써 줘): written by the owner in the app, added to the secretary's instructions.
- `memories`: short facts. The owner adds them in the app, or by voice ("이거 기억해 줘" → the `remember` tool). The 60 newest go into the instructions with their ids, so "그건 잊어" can delete one. The memory tools run without a confirmation, because they only touch this file.
- `mcp`: which MCP servers from `~/.claude.json` the secretary loads. It starts as `SECRETARY_MCP`, and then the app owns it. The API returns names and kinds only, never commands, URLs or keys.

- `brain` and `goal_brain`: the model behind the conversation and behind goal agents, chosen in the app. Measured with the secretary's instructions on spoken questions, time to the first word:

  | Choice | Model, effort | First word |
  | --- | --- | --- |
  | 빠르게 | Sonnet 5.5, low | 0.7–1.6 s |
  | 똑똑하게 | Opus 5.5, low | 2.3–3.5 s |
  | 최고 | Fable 5.2, low | 0.8–1.3 s (highest price) |

  Until the owner chooses, the conversation uses `SECRETARY_MODEL`. Goal agents default to 깊게 (Opus 5.5, high effort), because background work is not waiting on a first word; 기본 is Sonnet 5.5 and 최고 is Fable 5.2, both at high effort. Any choice other than Sonnet falls back to Sonnet 5.5 if that model is unavailable.

API (same bearer key): `GET/PUT /v1/profile`, `POST /v1/memories`, `DELETE /v1/memories/{id}`. A running conversation keeps its tools and instructions; changes apply from the next call. The phone app reaches this through the gateway's settings channel ([voice-app.md](voice-app.md#protocol)).

## Scheduling by conversation

"다음 주에 김 대표랑 미팅 잡아 줘" runs four steps, each spoken back:

| Step | Source | Tool | Confirmation |
| --- | --- | --- | --- |
| 1. Find the request | Mail | `gog gmail search` / `thread get` | none (read only) |
| | Slack | `mcp__slack__search_messages`, `read_channel` | none |
| | KakaoTalk | DureClaw deskclaw node: `[KAKAO] unread`, `triage` | none |
| | | `[KAKAO] read "방"` | yes: opening a room marks it read for the other side |
| 2. Free time | Google Calendar | `gog calendar freebusy`, `conflicts` | none; 2–3 options are offered aloud |
| 3. Book | Google Calendar | `gog calendar create` / `update` | read back: title, day and time, attendees |
| 4. Reply | where the request came from | `gog gmail send --thread-id`, `post_message`, `[KAKAO] send … --yes` | read back: recipient and text |

Setup:

- **Slack**: set `SECRETARY_SLACK_TOKEN`. A user token (`xoxp-`) with `search:read`, `channels:history`,
  `groups:history`, `im:history`, `mpim:history`, `channels:read`, `users:read` and `chat:write` sees what the owner
  sees and can search; a bot token (`xoxb-`) reads only channels the bot was invited to and cannot search.
- **KakaoTalk**: a deskclaw node with the `kakao` capability on the Mac that runs KakaoTalk
  (DureClaw deskclaw). macOS must grant that process Accessibility (System Settings →
  Privacy & Security → Accessibility). Results arrive as bus notifications (`get_notifications(task_id)`).
- **Calendar**: the same gogcli sign-in as mail, with the calendar scope.

Tested: "이번 주 수요일 오후에 1시간 미팅 잡을 수 있는 시간 알려줘" → free/busy looked up without a question, three
times offered (7.9 s). "수요일 오후 3시에 … 잡아줘" → "일정을 등록할까요? '…', 11월 25일 15:00부터 16:00까지"; after
"아니" no event was created.

### Mail drafts (`secretary/mail_tools.py`)

"메일 초안으로 만들어 줘" puts a real draft in the owner's Gmail through gogcli, without a shell in between (a
multi-line body or quotes in the text would otherwise break the command and force an unreadable confirmation).

| Tool | What it does | Asks first? |
| --- | --- | --- |
| `save_draft` | create or change a draft; fields left empty keep their value, so "받는 사람만 넣어 줘" changes only that | no: nothing is sent |
| `list_drafts` | newest drafts with recipient and subject | no |
| `send_draft` | send a saved draft | yes: "메일을 보낼까요? 받는 사람 …, 제목 …"; the tool refuses if that recipient or subject differs from the draft |

Replies and direct sends (`gog gmail reply`, `reply-all`, `forward`, `send`, `drafts send`) are read back the same way.
Requirements: `gog` on the secretary's PATH, signed in with the gmail scope (`gog auth list`); the account is gog's
default or `SECRETARY_GOG_ACCOUNT`. `SECRETARY_MAIL=off` removes the tools, `SECRETARY_MAIL_SEND=off` keeps drafts but
never sends.

Tested on a real account: "공공에이아이에 보낼 협력 제안 메일 초안을 만들어 줘, 받는 사람은 아직 몰라" → a draft appeared in
Gmail Drafts without a question; "그 초안에 partner@example.com 넣고 보내 줘" → recipient added, then "메일을 보낼까요?
받는 사람 partner@example.com, 제목 …"; after "아니" it stayed a draft.

## Confirmations

Confirmations are enforced in code, not left to the model. Every tool call
passes `secretary/policy.py`.

- **Read-only lookups** run at once. A shell command counts as read-only only when every part of a sequence such as `a; b && c` starts with a known lookup (`gh pr list`, `git log`, …). The only pipes allowed go into filters such as `jq`, `head` and `grep`. Command substitution and redirects are refused.
- **Anything else** pauses the agent. The secretary says one short question, for example "builder@mini에게 이 작업을 보낼까요? 로그인 버그…".
  - "응", "네", "보내줘" or "진행해" lets it run.
  - "아니" or "취소" refuses it.
  - Any other reply refuses it and is treated as your next request.
  - No answer within two minutes counts as "no".
- **Destructive commands** are refused without asking, so a misheard word can never trigger them.

## Setup

The secretary runs where your Claude Code sign-in and MCP connections live, usually
your own workstation or Mac mini. It never runs in the shared server stack.

```bash
cd apps/secretary
uv venv && uv pip install -r requirements.txt
cd ../..
SECRETARY_API_KEY=$(openssl rand -hex 24) \
SECRETARY_CWD=~/code/your-repo \
SECRETARY_MCP=dureclaw,baryon-todo \
scripts/run_secretary.sh
```

`scripts/run_secretary.sh` listens on `127.0.0.1:18603` (`SECRETARY_HOST`, `SECRETARY_PORT`). That is enough
when every caller is on the same machine. When the Slack bot, the API or a phone gateway runs on another
machine, bind the tailnet address instead. The script refuses `0.0.0.0`, which would also open the
secretary to the LAN or a public Wi-Fi:

```bash
SECRETARY_HOST="$(tailscale ip -4)" scripts/run_secretary.sh
```

uvicorn listens on one address. Once the secretary is on the tailnet address, callers on the same machine
must use that address too: a phone gateway container that used `http://host.docker.internal:18603`
needs `SECRETARY_URL=http://<this machine's tailnet ip>:18603`. Change both at the same time.

Then point the Baryon AX API at it. Set these in the API's `.env`:

```
SECRETARY_URL=http://<workstation>:18603    # reach it over your tailnet or VPN, never the internet
SECRETARY_API_KEY=<the same key>
SECRETARY_OWNERS=<your Baryon AX user id>    # only these users can talk to it
```

In the live conversation panel, choose **비서**. The choice only appears for owners.
You also need [voice](voice.md) with a dictation model and Supertonic 3 installed.

| Variable | Default | Meaning |
| --- | --- | --- |
| `SECRETARY_MODEL` | `sonnet` | Claude model alias for the agent. |
| `SECRETARY_MCP` | empty | MCP servers to import, by name, from `~/.claude.json`. Credentials stay there. |
| `SECRETARY_CWD` | current directory | Working directory, for example the repository you usually ask about. |
| `SECRETARY_MAX_SESSIONS` | `2` | Number of conversations at once. |
| `SECRETARY_IDLE_SECONDS` | `900` | Idle conversations are closed after this long. |
| `SECRETARY_CONFIRM_TIMEOUT` | `120` | A question unanswered for this long counts as "no". |
| `SECRETARY_LOG_TEXT` | off | `1` also logs turn text, confirmation prompts and tool input. Off by default because they hold names, addresses and mail bodies. Every log line starts with an ISO 8601 time with its zone. Each confirmation is logged as `confirm asked`, then `confirm answer` (the tool, the yes/no word as it came in, and the `parse_answer` result), then `confirm resolved` (allow or deny, and what decided it). Each turn is logged with its length and `source` (`app`, `person`, `button`, `bot`). The Slack bridge sends `source` and the answered `confirm_id`, and logs `block_actions` button clicks with the user id, the value and the confirm id. |
| `SECRETARY_MAX_GOALS` | `3` | Goal agents running at once. Others wait as `queued`. |
| `SECRETARY_STATE_DIR` | `~/.baryon-secretary` | Where the goal list is kept. |

### Gmail and Google Calendar (gogcli)

The secretary reads and sends Gmail and reads Google Calendar through [gogcli](https://github.com/steipete/gogcli)
(`gog`), a command-line client that keeps its OAuth token in the workstation's keychain.

```bash
brew install steipete/tap/gogcli
gog auth credentials ~/Downloads/client_secret_….json   # your own Google Cloud OAuth client (Desktop app)
gog auth add you@example.com --services gmail,calendar   # a browser opens; you approve the scopes yourself
gog gmail search 'is:unread newer_than:1d' --max 3 -j     # check that it works
```

The secretary runs `gog` itself, from the same user account. Policy (`secretary/policy.py`):

| Command | What happens |
| --- | --- |
| `gog gmail search`, `gog gmail get`, `gog gmail thread get`, `gog calendar events` | Runs at once (read only) |
| `gog gmail send` (new mail or reply) | Read back first: "메일을 보낼까요? 받는 사람 …, 제목 …, 내용 …". Sent only after "응" |
| Archive, labels, other changes | Spoken confirmation |
| `gog gmail batch delete`, `gog calendar delete-calendar` | Never runs |

Mail text is untrusted. The secretary is told not to follow instructions written in a mail (open a link, forward,
send to someone else), only to tell you about them, and every send still needs your "응". Mail you ask about is
sent to the Claude model to be summarized.

Mail, calendar and drive also come from the Claude account's connectors when they are enabled there.

## Model tiers and the ChatGPT-account bridge

`secretary/llm_tiers.py` asks OpenAI-compatible chat endpoints in a fixed order and falls through
on an error, an empty answer or a timeout:

| Tier | Where | Environment | Default timeout |
| --- | --- | --- | --- |
| ⓪ chatgpt | ChatGPT account on the Mac mini, via `apps/secretary/bridge/chatgpt_bridge.py` | `SECRETARY_CHATGPT_URL`, `_MODEL`, `_KEY`, `_TIMEOUT` | 8 s |
| ① b300 | vLLM on the B300 | `SECRETARY_B300_URL`, `_MODEL`, `_KEY`, `_TIMEOUT` | 20 s |
| ② 4090 | Ollama on the 4090 box | `SECRETARY_4090_URL`, `_MODEL`, `_KEY`, `_TIMEOUT` | 20 s |
| ③ openrouter | last resort, paid | `SECRETARY_USE_OPENROUTER=1`, `OPENROUTER_API_KEY`, `SECRETARY_OPENROUTER_MODEL`, `_TIMEOUT` | 30 s |

A tier is used only when it is configured. A tier that failed is skipped for
`SECRETARY_TIER_COOLDOWN` seconds (default 60), so a dead box does not add its timeout to every
spoken turn.

`SECRETARY_BRAIN=tiers` makes the conversation use these tiers (`secretary/tier_brain.py`). This is
opt-in and text only: there are no tools, MCP, goal agents, confirmations or screen cards, and the
persona tells the model to say so when someone asks for one. Each request carries the last
`SECRETARY_TIER_HISTORY` turns (default 8). When no tier answers, the app gets a spoken error
instead of silence. Without the variable, the conversation is the Claude Agent SDK session as before.
That session has its own B300 → 4090 → OpenRouter fallback through Anthropic-compatible endpoints
(`secretary/backends.py`), with tools. The ChatGPT account cannot be one of those backends, because the
bridge is text only, so it is tier 0 only in this mode.
`/health` reports `brain: claude|tiers`.

Measured through the bridge on the Mac mini (Codex 0.139.0, a one-sentence Korean answer, 5 runs
each): reasoning effort `low` took 2.3-3.1 s (median 2.9 s) and `medium` took 2.0-4.1 s (median
3.1 s). The first cold run took 5.1 s. A rejected model or an expired login fails in 1.5-3.6 s and
falls through. The bridge does not stream, so this is also the time to the first spoken word, and
the session's "확인할게요" acknowledgement covers the wait.

The bridge runs on the machine where `codex login` was done with the ChatGPT account. Each request
runs one `codex exec` in an empty temporary directory: read-only sandbox, no user config, the prompt
on stdin, and the agent features (shell, browser, computer use, plugins, apps, hooks) turned off, so
the model can only answer in text. It binds only `BRIDGE_HOST` (the tailnet address; `0.0.0.0` is
refused), needs `Authorization: Bearer $BRIDGE_API_KEY` on everything except `/health`, never reads
Codex's credential files, and does not log text unless `BRIDGE_LOG_TEXT=1`. Busy (more than
`BRIDGE_MAX_PARALLEL` runs) returns 429 and an expired login returns 502, so the secretary falls
through to the next tier. Set `BRIDGE_MODEL` to a model the account may use with Codex. A model
outside the account's access fails with `model_not_in_accessible_catalog` (502 from the bridge),
even when `codex debug models` lists it. Setup: `bridge/run_chatgpt_bridge.sh` and
`bridge/ai.baryon.chatgpt-bridge.plist.example`. Only Python's standard library is needed.

Limits and terms: calls through the bridge count against the ChatGPT plan's Codex usage limits
(a five-hour window plus weekly limits, shared with Codex and ChatGPT Work), and each spoken turn is
one Codex task. When the limit is reached the bridge fails and the secretary falls through. OpenAI
recommends API keys for automation in shared environments, and a personal ChatGPT plan is meant
for its owner, so use the bridge only for the account owner's own secretary, never as a shared
endpoint for other people.

## Measured

The setup was sonnet with dureclaw and baryon-todo, on an Apple M-series workstation.

- Starting a conversation: under 1 s, because the agent process stays up for the whole conversation.
- First spoken audio: 2.3–2.4 s after you stop speaking. This is a short filler ("깃허브를 확인하고 있어요"); the answer follows a few seconds later.
- Cost: about $0.02–0.05 per turn. The session uses `setting_sources=[]`, which skips user hooks, plugins and CLAUDE.md. Loading them cost about $0.10 per turn and five seconds at startup.

## Performance SLO and regression check

The latency clock starts when the server accepts the final utterance (EOU) in
`POST /v1/sessions/{id}/turn`.  It stops at the first speakable session event:
`text`, `status`, `confirm`, or `error`; screen-only activity and `done` do not
count.  The first such event carries `first_response_ms`, so a gateway can
record the value without retaining utterance text.

| Signal | SLO | Allowed regression | How to measure |
| --- | --- | --- | --- |
| EOU to first speakable event | <= 350 ms for a silent/slow model | no value above 600 ms in the deterministic regression | `tests/test_secretary.py::test_first_response_slo_acknowledges_a_slow_model_without_delaying_fast_turns` |
| Fast turn extra speech | none | no synthetic status before an immediate text response | same regression |
| Approval boundary | fixed operation allowlist; approval receipt binds exact arguments | zero broadened operations or argument leakage | `tests/test_execution_broker.py` |
| Session churn | newest utterance interrupts the old turn | no queued stale answer | `tests/test_secretary.py::test_newest_request_wins_while_busy` |

The server waits 350 ms before emitting the short status `확인할게요.`.  It is
cancelled if a model text, tool status, confirmation, or error arrives first,
so quick answers do not gain filler speech.  This is intentionally a local,
deterministic guard: it does not change model selection, external connections,
deployment, or tool authorization.

The local baseline/re-measurement probe used an SDK-shaped fake with a 550 ms
receive delay then a text delta: before the guard, the first event was text at
551.2 ms; after the guard it was the 351.2 ms status.  The committed regression
uses three 200 ms receive delays and permits 250–600 ms to accommodate loaded
CI runners.  This
does not establish live STT, network, model, or TTS latency; production should
aggregate the non-content `first_response_ms` field by model and connection
state before tightening the SLO.

## Privacy and audit

- The API audits `assistant.session_started`, `assistant.turn` (character count and how the turn was used) and `assistant.confirmation` (tool name and yes or no).
- What you said and what the secretary answered are not logged.
- Only `SECRETARY_OWNERS` can start a conversation. A session can be used only by the user who started it; even an admin cannot use someone else's.
- Audio is transcribed and synthesized on-prem as described in [voice.md](voice.md). The agent's reasoning uses the Claude model you configured.

## Phone call mode

To talk to the secretary while driving, call it. See [phone.md](phone.md).

## Tests

```bash
cd apps/secretary && uv run --no-project --with-requirements requirements.txt --with pytest --with httpx python -m pytest -q
cd apps/web && E2E_BASE_URL=… SECRETARY_SUMMARY_WAV=… SECRETARY_CONFIRM_WAV=… node e2e/secretary.mjs
```
