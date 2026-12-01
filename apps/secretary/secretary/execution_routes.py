"""HTTP boundary for the fixed-operation execution broker.

Kept separate from ``server.py`` so this API can evolve without broadening the
conversation/MCP boundary.  The server supplies authentication and the broker.
"""

from __future__ import annotations

from collections.abc import Callable
from typing import Any

from fastapi import APIRouter, Header, HTTPException
from pydantic import BaseModel, Field

from .execution_broker import BrokerError, ExecutionBroker


class ExecutionRequest(BaseModel):
    operation: str = Field(pattern=r"^[a-z][a-z0-9_.-]{2,63}$")
    arguments: dict[str, Any] = Field(default_factory=dict)
    idempotency_key: str = Field(min_length=8, max_length=128)


class ApprovalDecision(BaseModel):
    approve: bool


def make_router(require_key: Callable[[str | None], None], broker: Callable[[], ExecutionBroker]) -> APIRouter:
    router = APIRouter(prefix="/v1/executions", tags=["execution"])

    def guarded(authorization: str | None) -> ExecutionBroker:
        require_key(authorization)
        return broker()

    def failure(error: BrokerError) -> HTTPException:
        code = str(error)
        return HTTPException(404 if code == "receipt_not_found" else 409 if code.endswith("not_pending") else 422, code)

    @router.get("/operations")
    async def operations(authorization: str | None = Header(None)) -> dict:
        return {"version": 1, "operations": guarded(authorization).inventory()}

    @router.get("/pending")
    async def pending(authorization: str | None = Header(None)) -> dict:
        return {"data": guarded(authorization).pending()}

    @router.post("")
    async def request(body: ExecutionRequest, authorization: str | None = Header(None)) -> dict:
        try:
            return await guarded(authorization).request(body.operation, body.arguments, body.idempotency_key)
        except BrokerError as error:
            raise failure(error) from error

    @router.get("/{receipt_id}")
    async def receipt(receipt_id: str, authorization: str | None = Header(None)) -> dict:
        try:
            return guarded(authorization).get(receipt_id)
        except BrokerError as error:
            raise failure(error) from error

    @router.post("/{receipt_id}/approval")
    async def approval(receipt_id: str, body: ApprovalDecision, authorization: str | None = Header(None)) -> dict:
        try:
            return await guarded(authorization).decide(receipt_id, approve=body.approve)
        except BrokerError as error:
            raise failure(error) from error

    @router.post("/{receipt_id}/cancel")
    async def cancel(receipt_id: str, authorization: str | None = Header(None)) -> dict:
        try:
            return await guarded(authorization).cancel(receipt_id)
        except BrokerError as error:
            raise failure(error) from error

    return router
