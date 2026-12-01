"""Versioned, read-only capability-schema projections.

This is deliberately an adapter, rather than a runtime registry.  The
connector catalog knows what Baryon can describe, but does not know whether a
customer installed an adapter, completed OAuth, or can execute a tool.  Those
states must remain ``unknown``/``unavailable`` until a future credentialed
broker supplies them.
"""

from __future__ import annotations

from typing import Any, Iterable

from .connectors import Connector


SCHEMA_VERSION = 1


def status(*, installation: str, connection: str, oauth: str, execution: str) -> dict[str, str]:
    """Return the four independently reported states used by schema v1."""
    return {
        "installation": installation,
        "connection": connection,
        "oauth": oauth,
        "execution": execution,
    }


def connector_catalog_schema(connectors: Iterable[Connector]) -> dict[str, Any]:
    """Project the static Baryon connector catalog into capability-schema v1.

    No gateway configuration is consulted here.  In particular, this function
    must not turn a configured service token into a claim that any individual
    SaaS connector is authorized or executable.
    """
    items = []
    for connector in connectors:
        items.append({
            "id": f"connector:{connector.id}",
            "kind": "connector",
            "label": connector.name,
            "source": "baryon-connector-catalog",
            "category": connector.category,
            "auth_type": connector.auth,
            "status": status(
                installation="unknown",
                connection="unknown",
                oauth="unknown" if connector.auth == "oauth2" else "not_applicable",
                execution="unavailable",
            ),
            # Names and stable catalog IDs are useful for a client to explain
            # a capability.  Schemas, arguments, gateway command names and
            # endpoint details are intentionally omitted.
            "tools": [
                {"id": tool.id, "name": tool.name, "risk": tool.risk}
                for tool in connector.actions
            ],
        })
    return {
        "schema_version": SCHEMA_VERSION,
        "read_only": True,
        "adapters": [{
            "id": "baryon-connector-catalog",
            "status": status(
                installation="installed",
                connection="unknown",
                oauth="not_applicable",
                execution="unavailable",
            ),
        }],
        "capabilities": items,
    }
