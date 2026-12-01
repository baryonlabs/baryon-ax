# Mobile assistant identity and error contract

The API forwards the already-verified principal, organization, roles, and (when
present) delegated service to the secretary in `X-Baryon-*` headers. The
secretary accepts those headers only on its existing authenticated API-key hop,
binds the principal to the session owner, and attaches the provenance to its
tool-policy and approval audit logs. The phone gateway supplies its configured
owner as the principal for its direct, device-token-authenticated calls.

Neither bearer keys nor phone device tokens are forwarded in this provenance,
included in an error body, or written to the UI. API audit records remain
metadata-only and retain the existing `acting_service` field for delegated API
requests.

All assistant boundaries use these error values:

| Code | Meaning | Safe retry hint |
| --- | --- | --- |
| `unavailable` | A relay or secretary cannot serve the request now | Try again shortly. |
| `forbidden` | The caller, device, or operation is not permitted | Check the authorized account/device or use a supported action. |
| `approval_required` | A protected action awaits a person | Review the approval prompt. |
| `invalid_input` | The request or referenced session is invalid | Correct the input or start a session again. |

The execution-broker and capability work may consume the same codes without
changing this identity envelope. This change does not add OAuth, credential
storage, deployment configuration, or arbitrary tool execution.
