"""Small, approval-bound execution broker for the mobile secretary.

This is deliberately *not* an MCP proxy.  A caller can only name an operation
registered in this process, with the exact input schema declared here.  In
particular it never accepts an MCP server/tool name, a shell command, OAuth
material, or credentials from the phone.
"""

from __future__ import annotations

import asyncio
import hashlib
import json
import re
import secrets
import time
from collections.abc import Awaitable, Callable
from dataclasses import dataclass
from typing import Any


class BrokerError(ValueError):
    """A safe error code suitable for the phone client."""


Executor = Callable[[dict[str, Any]], Awaitable[dict[str, Any]]]
Describe = Callable[[dict[str, Any]], tuple[str, str]]


@dataclass(frozen=True)
class Operation:
    """One locally installed operation; no dynamic tools are admitted."""

    id: str
    schema: dict[str, dict[str, Any]]
    describe: Describe
    execute: Executor


@dataclass
class Receipt:
    id: str
    operation: str
    target: str
    summary: str
    digest: str
    expires_at: float
    created_at: float
    idempotency_key: str
    state: str = "pending"  # pending | approved | rejected | cancelled | expired | completed | failed
    confirmed_at: float | None = None
    rejected_at: float | None = None
    result: dict[str, Any] | None = None

    def public(self) -> dict[str, Any]:
        return {
            "id": self.id, "operation": self.operation, "target": self.target,
            "summary": self.summary, "digest": self.digest, "expires_at": self.expires_at,
            "created_at": self.created_at, "state": self.state,
            "confirmed_at": self.confirmed_at, "rejected_at": self.rejected_at,
        }


class ExecutionBroker:
    """Keep approval state and execute only pre-registered operations.

    Idempotency is scoped to ``(operation, idempotency_key)``.  Reusing a key
    with different input is rejected rather than silently changing an approved
    request.  Audit events intentionally retain no operation arguments.
    """

    def __init__(self, *, now: Callable[[], float] = time.time, expiry_seconds: float = 120.0) -> None:
        self.now, self.expiry_seconds = now, expiry_seconds
        self.operations: dict[str, Operation] = {}
        self.receipts: dict[str, Receipt] = {}
        self._arguments: dict[str, dict[str, Any]] = {}  # private; never returned or audited
        self.idempotency: dict[tuple[str, str], str] = {}
        self.audit: list[dict[str, Any]] = []
        self._lock = asyncio.Lock()

    def register(self, operation: Operation) -> None:
        if not re.fullmatch(r"[a-z][a-z0-9_.-]{2,63}", operation.id):
            raise ValueError("invalid operation id")
        if operation.id in self.operations:
            raise ValueError("operation already registered")
        self.operations[operation.id] = operation

    def inventory(self) -> list[dict[str, Any]]:
        return [{"id": item.id, "schema": item.schema, "approval_required": True}
                for item in self.operations.values()]

    def _event(self, kind: str, receipt: Receipt, **extra: Any) -> None:
        self.audit.append({"at": self.now(), "type": kind, "receipt_id": receipt.id,
                           "operation": receipt.operation, "target": receipt.target, **extra})
        del self.audit[:-500]

    @staticmethod
    def _digest(operation: str, arguments: dict[str, Any]) -> str:
        body = json.dumps({"operation": operation, "arguments": arguments}, sort_keys=True,
                          separators=(",", ":"), ensure_ascii=False)
        return hashlib.sha256(body.encode()).hexdigest()

    @staticmethod
    def _validate(schema: dict[str, dict[str, Any]], arguments: Any) -> dict[str, Any]:
        if not isinstance(arguments, dict):
            raise BrokerError("invalid_input")
        if set(arguments) - set(schema):
            raise BrokerError("invalid_input")
        clean: dict[str, Any] = {}
        for name, rules in schema.items():
            value = arguments.get(name)
            if value is None:
                if rules.get("required"):
                    raise BrokerError("invalid_input")
                continue
            if rules.get("type") == "string" and (not isinstance(value, str) or len(value) > rules.get("max", 2000)):
                raise BrokerError("invalid_input")
            if rules.get("type") == "boolean" and not isinstance(value, bool):
                raise BrokerError("invalid_input")
            clean[name] = value.strip() if isinstance(value, str) else value
        return clean

    async def request(self, operation_id: str, arguments: dict[str, Any], idempotency_key: str) -> dict[str, Any]:
        if not re.fullmatch(r"[A-Za-z0-9_-]{8,128}", idempotency_key):
            raise BrokerError("invalid_idempotency_key")
        operation = self.operations.get(operation_id)
        if operation is None:
            raise BrokerError("operation_not_allowed")
        clean = self._validate(operation.schema, arguments)
        digest = self._digest(operation_id, clean)
        async with self._lock:
            prior_id = self.idempotency.get((operation_id, idempotency_key))
            if prior_id:
                prior = self.receipts[prior_id]
                if prior.digest != digest:
                    raise BrokerError("idempotency_conflict")
                return prior.public()
            target, summary = operation.describe(clean)
            receipt = Receipt(secrets.token_urlsafe(18), operation_id, target[:160], summary[:500], digest,
                              self.now() + self.expiry_seconds, self.now(), idempotency_key)
            self.receipts[receipt.id] = receipt
            self._arguments[receipt.id] = clean
            self.idempotency[(operation_id, idempotency_key)] = receipt.id
            self._event("execution.requested", receipt)
            return receipt.public()

    def _get_pending(self, receipt_id: str) -> Receipt:
        receipt = self.receipts.get(receipt_id)
        if receipt is None:
            raise BrokerError("receipt_not_found")
        if receipt.state != "pending":
            raise BrokerError("receipt_not_pending")
        if self.now() >= receipt.expires_at:
            receipt.state = "expired"
            self._event("approval.expired", receipt)
            raise BrokerError("receipt_expired")
        return receipt

    async def decide(self, receipt_id: str, *, approve: bool) -> dict[str, Any]:
        async with self._lock:
            receipt = self._get_pending(receipt_id)
            if not approve:
                receipt.state, receipt.rejected_at = "rejected", self.now()
                self._event("approval.rejected", receipt)
                return receipt.public()
            receipt.state, receipt.confirmed_at = "approved", self.now()
            self._event("approval.confirmed", receipt)
            operation = self.operations[receipt.operation]
        # Execute outside the state lock; cancellation cannot undo a completed external action.
        try:
            result = await operation.execute(dict(self._arguments[receipt.id], receipt_id=receipt.id))
        except Exception:  # executor details remain in protected service logs
            async with self._lock:
                receipt.state = "failed"
                self._event("execution.failed", receipt)
                return receipt.public()
        async with self._lock:
            receipt.state, receipt.result = "completed", result
            self._event("execution.completed", receipt)
            return receipt.public()

    async def cancel(self, receipt_id: str) -> dict[str, Any]:
        async with self._lock:
            receipt = self._get_pending(receipt_id)
            receipt.state = "cancelled"
            self._event("execution.cancelled", receipt)
            return receipt.public()

    def get(self, receipt_id: str) -> dict[str, Any]:
        receipt = self.receipts.get(receipt_id)
        if receipt is None:
            raise BrokerError("receipt_not_found")
        if receipt.state == "pending" and self.now() >= receipt.expires_at:
            receipt.state = "expired"
            self._event("approval.expired", receipt)
        return receipt.public()

    def pending(self) -> list[dict[str, Any]]:
        """Receipts the owner may still approve, with no private arguments."""
        return [self.get(item.id) for item in self.receipts.values() if item.state == "pending"]
