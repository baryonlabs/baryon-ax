"""Voice secretary bridge (apps/secretary).

The secretary runs on the operator's workstation, where Claude Code and its MCP
connections (mail, calendar, to-dos, the DureClaw fleet) are signed in. It can read
mail and dispatch work, so only the users listed in SECRETARY_OWNERS may talk to it,
and every conversation is tied to the user who started it.
"""

from __future__ import annotations

import os
import re
from dataclasses import dataclass, field

import httpx


@dataclass
class AssistantConfig:
    base_url: str
    api_key: str
    owners: frozenset[str] = field(default_factory=frozenset)

    @classmethod
    def from_env(cls) -> "AssistantConfig":
        return cls(
            base_url=os.getenv("SECRETARY_URL", "").strip().rstrip("/"),
            api_key=os.getenv("SECRETARY_API_KEY", "").strip(),
            owners=frozenset(owner.strip() for owner in os.getenv("SECRETARY_OWNERS", "").split(",") if owner.strip()),
        )

    @property
    def enabled(self) -> bool:
        return bool(self.base_url and self.api_key and self.owners)

    def allowed(self, user_id: str) -> bool:
        return self.enabled and user_id in self.owners

    def headers(self) -> dict[str, str]:
        return {"Authorization": f"Bearer {self.api_key}"}


class AssistantUnavailable(Exception):
    pass


_IDENTITY_VALUE = re.compile(r"[A-Za-z0-9:._@-]{1,128}")


def provenance_headers(principal, delegated_by: str | None = None) -> dict[str, str]:
    """Forward only verified, non-secret caller provenance to the secretary."""
    headers: dict[str, str] = {}
    for name, value in (("X-Baryon-Principal", str(principal.user_id)),
                        ("X-Baryon-Organization", str(principal.organization_id)),
                        ("X-Baryon-Delegated-By", str(delegated_by or ""))):
        if value and _IDENTITY_VALUE.fullmatch(value):
            headers[name] = value
    roles = sorted(str(role) for role in principal.roles)
    if roles and all(_IDENTITY_VALUE.fullmatch(role) for role in roles):
        headers["X-Baryon-Roles"] = ",".join(roles)
    return headers


async def call(config: AssistantConfig, method: str, path: str, *, timeout: float = 30.0, **kwargs) -> tuple[int, dict]:
    extra_headers = kwargs.pop("headers", {})
    try:
        async with httpx.AsyncClient(timeout=timeout) as client:
            response = await client.request(method, f"{config.base_url}{path}", headers={**config.headers(), **extra_headers}, **kwargs)
    except httpx.HTTPError as error:
        raise AssistantUnavailable(f"voice secretary unreachable: {type(error).__name__}") from error
    try:
        body = response.json()
    except ValueError:
        body = {"detail": response.text[:200]}
    return response.status_code, body
