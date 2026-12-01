# Mobile execution broker

The mobile client never invokes a shell command or an MCP method.  The secretary's
`ExecutionBroker` accepts only operations registered in code by the workstation
service.  Each operation declares its exact small input schema, summary and target;
unknown fields, unknown operations, arbitrary MCP names, credentials and OAuth data
are rejected before an approval is made.

## Contract

`request(operation, arguments, idempotency_key)` creates one approval receipt.  Its
public form contains the opaque receipt id, operation, target, human-readable summary,
operation digest and expiry, but not arguments or secrets.  Reusing an idempotency key
is safe only when the canonical operation input has the same digest; otherwise the
broker returns `idempotency_conflict`.

Only a pending, unexpired receipt can be confirmed, rejected or cancelled.  A confirm
executes the pre-registered adapter exactly once; a reject, cancel or expiry never
executes it.  Each transition emits a bounded, argument-free audit event:
`execution.requested`, `approval.confirmed`, `approval.rejected`,
`approval.expired`, `execution.cancelled`, `execution.completed` or
`execution.failed`.

## Integration boundary

An adapter must be installed by the workstation service in code, not supplied by the
phone.  It receives only the broker receipt id at execution time.  Adding a connector
therefore requires a separately reviewed operation schema and an adapter that obtains
scoped credentials locally; this broker does not provision OAuth or expose credentials.
The existing conversation path remains governed by `policy.decide()` and its spoken
confirmation.  This module does not proxy arbitrary MCP calls, and it does not deploy
anything.
