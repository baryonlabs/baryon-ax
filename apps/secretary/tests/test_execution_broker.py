from __future__ import annotations

import asyncio

import pytest
from fastapi import FastAPI, HTTPException
from fastapi.testclient import TestClient

from secretary.execution_broker import BrokerError, ExecutionBroker, Operation
from secretary.execution_routes import make_router


def broker(clock=lambda: 100.0):
    calls = []

    async def execute(payload):
        calls.append(payload)
        return {"ok": True}

    item = Operation("mail.send_draft", {"draft_id": {"type": "string", "required": True, "max": 40}},
                     lambda value: ("recipient@example.test", f"Send draft {value['draft_id']}"), execute)
    service = ExecutionBroker(now=clock, expiry_seconds=10)
    service.register(item)
    return service, calls


def test_allowlist_schema_and_idempotency_are_bound_to_the_same_digest() -> None:
    async def run():
        service, _ = broker()
        first = await service.request("mail.send_draft", {"draft_id": "d1"}, "mobile-key-1")
        assert (await service.request("mail.send_draft", {"draft_id": "d1"}, "mobile-key-1"))["id"] == first["id"]
        with pytest.raises(BrokerError, match="idempotency_conflict"):
            await service.request("mail.send_draft", {"draft_id": "d2"}, "mobile-key-1")
        with pytest.raises(BrokerError, match="operation_not_allowed"):
            await service.request("mcp.anything", {}, "mobile-key-2")
        with pytest.raises(BrokerError, match="invalid_input"):
            await service.request("mail.send_draft", {"draft_id": "d1", "token": "no"}, "mobile-key-3")
    asyncio.run(run())


def test_receipt_approval_rejection_cancellation_and_audit() -> None:
    async def run():
        service, calls = broker()
        pending = await service.request("mail.send_draft", {"draft_id": "d1"}, "mobile-key-1")
        assert {"target", "summary", "expires_at", "digest"} <= pending.keys()
        done = await service.decide(pending["id"], approve=True)
        assert done["state"] == "completed" and calls == [{"draft_id": "d1", "receipt_id": pending["id"]}]
        denied = await service.request("mail.send_draft", {"draft_id": "d2"}, "mobile-key-2")
        assert (await service.decide(denied["id"], approve=False))["state"] == "rejected"
        cancelled = await service.request("mail.send_draft", {"draft_id": "d3"}, "mobile-key-3")
        assert (await service.cancel(cancelled["id"]))["state"] == "cancelled"
        assert [event["type"] for event in service.audit] == ["execution.requested", "approval.confirmed", "execution.completed", "execution.requested", "approval.rejected", "execution.requested", "execution.cancelled"]
        assert all("arguments" not in event for event in service.audit)
    asyncio.run(run())


def test_expired_receipt_cannot_be_approved() -> None:
    now = [100.0]
    async def run():
        service, calls = broker(lambda: now[0])
        receipt = await service.request("mail.send_draft", {"draft_id": "d1"}, "mobile-key-1")
        now[0] = 111.0
        with pytest.raises(BrokerError, match="receipt_expired"):
            await service.decide(receipt["id"], approve=True)
        assert calls == [] and service.get(receipt["id"])["state"] == "expired"
    asyncio.run(run())


def test_http_boundary_requires_auth_and_exposes_no_arbitrary_mcp() -> None:
    service, _ = broker()
    app = FastAPI()

    def require_key(value):
        if value != "Bearer test":
            raise HTTPException(401)

    app.include_router(make_router(require_key, lambda: service))
    client = TestClient(app)
    assert client.get("/v1/executions/operations").status_code == 401
    response = client.post("/v1/executions", headers={"Authorization": "Bearer test"}, json={
        "operation": "mcp.run", "arguments": {}, "idempotency_key": "mobile-key-1"})
    assert response.status_code == 422 and response.json()["detail"] == "operation_not_allowed"
