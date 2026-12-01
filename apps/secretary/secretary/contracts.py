"""Public, non-secret contract shared by the assistant relay boundaries."""

from __future__ import annotations

import re
from dataclasses import dataclass

_VALUE = re.compile(r"[A-Za-z0-9:._@-]{1,128}")
_CODES = {"unavailable", "forbidden", "approval_required", "invalid_input"}


def error(code: str, message: str, retry: str) -> dict[str, str]:
    """Build a safe response without upstream details, bearer keys, or device tokens."""
    return {"code": code if code in _CODES else "unavailable", "message": message, "retry": retry}


@dataclass(frozen=True)
class CallerIdentity:
    """Caller provenance forwarded by an already authenticated API or gateway."""

    principal: str
    organization: str = ""
    roles: tuple[str, ...] = ()
    delegated_by: str = ""

    @classmethod
    def from_headers(cls, headers) -> "CallerIdentity | None":
        principal = (headers.get("x-baryon-principal") or "").strip()
        organization = (headers.get("x-baryon-organization") or "").strip()
        delegated_by = (headers.get("x-baryon-delegated-by") or "").strip()
        if not principal or any(value and not _VALUE.fullmatch(value) for value in (principal, organization, delegated_by)):
            return None
        roles = tuple(sorted({role for role in (headers.get("x-baryon-roles") or "").split(",")
                              if _VALUE.fullmatch(role)}))
        return cls(principal, organization, roles, delegated_by)

    def audit_fields(self) -> dict[str, object]:
        fields: dict[str, object] = {"principal": self.principal}
        if self.organization:
            fields["organization"] = self.organization
        if self.roles:
            fields["roles"] = list(self.roles)
        if self.delegated_by:
            fields["delegated_by"] = self.delegated_by
        return fields
