# Mobile assistant capability audit (phase 1)

This is an evidence-based inventory of the current Flutter voice assistant, phone gateway, and assistant services. It describes current behavior, not a promise that every catalogued connector is executable.

## Current inventory

| Area | Present now | Evidence | Execution boundary |
| --- | --- | --- | --- |
| Mobile client | Live conversation, streamed activity/confirmation/error states, profile/MCP choices, reminders and goal board | `apps/voice_app/lib/main.dart`, `board.dart`, `secretary_page.dart` | The client has only a device token and sends allow-listed settings requests. |
| Phone gateway | Audio/STT/TTS relay, confirmation speech, app WebSocket settings relay and notification relay | `deploy/phone/gateway/gateway.py` | `SETTINGS_OPS` is a fixed allow-list; it strips unknown request fields and never forwards the device token. |
| Conversation tools | Claude Agent SDK built-ins, configured MCP connections, memory, phone notifications and screen cards | `apps/secretary/secretary/session.py`, `profile.py`, `notify.py`, `screen.py` | `policy.decide()` labels every call `auto`, `confirm`, or `deny`; a confirmation expires and a no/timeout denies it. |
| Background goals | Parallel goal agents, progress, question/answer, cancel and app board | `apps/secretary/secretary/goals.py`, `server.py`, `apps/voice_app/lib/board.dart` | Goal permission confines files to its worktree and denies network/push/PR and external-MCP actions. |
| Baryon API/MCP | Streamable MCP tools for knowledge, curated connector/tool catalog and role-aware read/write decisions | `apps/api/src/baryon/mcp_server.py`, `connectors.py`, `main.py` | API auth/delegation applies caller identity; non-admin connector writes are marked approval-required. |
| Sandboxing | Goal worktree path validation and command/network deny list | `apps/secretary/secretary/goals.py` | This is a process-policy sandbox, not an OS/container sandbox; arbitrary conversation `Bash` remains confirmation-mediated. |

The connector catalog is metadata-only by design: `apps/api/src/baryon/connectors.py` and `docs/mcp-connectors.md` explicitly defer OAuth, credential vault, and gateway execution. A catalog entry must therefore never be represented to the user as a working integration until an adapter is installed and authorized.

## Phase-1 discovery contract

`GET /v1/capabilities` on the secretary is an authenticated, read-only inventory. It returns no credentials, MCP command lines, URLs, or tool arguments. The phone gateway exposes only `capabilities.get`, mapped to that endpoint through the existing allow-list; the Flutter profile screen renders availability plus the auto/confirmation/deny boundary.

The contract is intentionally descriptive. It neither grants permission nor executes a tool. Actual tool authorization stays at the point of execution in `policy.decide()` (and `goal_permission()` for agents), so an old app or a forged discovery response cannot widen authority.

## Issue breakdown

1. **Capability model unification:** map per-MCP tools and Baryon connector catalog entries into one versioned schema, including adapter installation and OAuth state. Do not expose connection secrets or endpoint configuration.
2. **Execution broker:** add an authenticated, audited adapter broker with per-tool input schemas, idempotency keys, scoped credentials, approval receipts, and cancellation. Do not route mobile requests directly to arbitrary MCP tools.
3. **Approval UX:** bind each confirmation to a stable operation digest (target, summary, expiry), render it in Flutter, and reject replayed approvals. Preserve spoken confirmation for hands-free use.
4. **Sandbox hardening:** run goals in an OS/container sandbox with egress allow-lists, resource limits, repository mounts, and artifact scanning; current worktree checks are useful but are not sufficient isolation for untrusted code.
5. **Identity propagation:** connect the API principal/delegation chain to the workstation secretary owner mapping, with tenant-scoped audit events for discovery, approval, and execution.
6. **Error contract:** replace gateway's status-only errors with stable, user-safe codes (`unavailable`, `forbidden`, `approval_required`, `invalid_input`) and retry guidance; retain detailed diagnostics only in protected logs.

## Test evidence

- `apps/secretary/tests/test_secretary.py -k capability_inventory`: capability inventory requires the secretary key and excludes configured secrets.
- `deploy/phone/gateway/test_gateway.py -k settings_requests`: the gateway relays `capabilities.get` only to `/v1/capabilities` through the existing allow-list.
- `flutter analyze` and `flutter test test/widget_test.dart` in `apps/voice_app`: clean analysis and 10 widget tests, including discovery rendering.

The full secretary suite currently cannot complete in this environment because `claude_agent_sdk` is absent; permission-flow tests fail with `ModuleNotFoundError` before exercising their assertions. This does not affect the new read-only endpoint test, which passes in isolation.
