# Mobile assistant capability schema

`GET /v1/capabilities` on the workstation secretary is the mobile client's
authenticated, read-only discovery endpoint. It returns **capability schema
v1**. The Baryon API exposes its static connector projection at
`GET /v1/capabilities/catalog`; both responses use the same top-level fields
(`schema_version`, `read_only`, `adapters`, `capabilities`) and the same status
object.

## Status contract

Every adapter and capability carries four independent fields. A client must not
collapse them into a single green/red indicator.

| Field | Meaning |
| --- | --- |
| `installation` | The local adapter is `installed`, `not_installed`, or `unknown`. |
| `connection` | A verified connection is `connected`, `not_connected`, or `unknown`. |
| `oauth` | OAuth is `authorized`, `not_authorized`, `not_applicable`, or `unknown`. |
| `execution` | The operation is `available`, `unavailable`, or `unknown`; this is not an authorization grant. |

The secretary profile knows only names, transport kinds, and whether an MCP
server is selected. It does not probe a server during discovery. Accordingly,
an enabled installed server has `connection`, `oauth`, and `execution` set to
`unknown`. A disabled or missing server is not executable. The catalog is
metadata-only, so its individual connector OAuth and installation state are
`unknown` and its execution is `unavailable`.

## Adapter boundary

`secretary-mcp-profile` projects the workstation's live configuration without
opening a connection. `baryon-connector-catalog` projects the API's curated
catalog without consulting a gateway, a credential vault, or a SaaS account.
The secretary reserves the catalog adapter with an unavailable status because
this phase deliberately makes no cross-service runtime request. Consumers may
render both snapshots, but must not treat separate snapshots as a verified
aggregate.

A later authenticated aggregation/broker layer may replace `unknown` values
with evidence-backed states. That layer must retain v1 field meanings and add
per-tool input schemas, credentials, OAuth refresh, execution approvals, and
auditing behind its own execution boundary. It must never put credentials,
endpoints, MCP command lines, or tool arguments in this discovery schema.

## Safety

The schema contains stable IDs, labels, categories, transport kind, risk, and
tool names only. It intentionally excludes credential values, credential
presence details, URLs/endpoints, MCP commands, and tool argument schemas or
values. Calling either endpoint performs no OAuth flow, network probe, tool
execution, or configuration update.
