"""Read-only capability-schema v1 projection for the workstation secretary.

The assistant owns only local configuration.  It never opens an MCP connection
or reads OAuth material while answering discovery, so a configured connection
is not represented as authenticated or executable without evidence.
"""

from __future__ import annotations

from typing import Any


SCHEMA_VERSION = 1


def status(*, installation: str, connection: str, oauth: str, execution: str) -> dict[str, str]:
    return {
        "installation": installation,
        "connection": connection,
        "oauth": oauth,
        "execution": execution,
    }


def _mcp_capability(connection: dict[str, Any]) -> dict[str, Any]:
    installed = bool(connection.get("installed"))
    enabled = bool(connection.get("enabled"))
    active = installed and enabled
    return {
        "id": f"mcp:{connection['name']}",
        "kind": "mcp_server",
        "label": connection["name"],
        "source": "secretary-mcp-profile",
        "transport": connection.get("kind", "other"),
        "enabled": enabled,
        "status": status(
            installation="installed" if installed else "not_installed",
            # The profile only says that a server is configured. It does not
            # probe it, so neither connection nor OAuth may be inferred.
            connection="unknown" if active else "not_connected",
            oauth="unknown",
            execution="unknown" if active else "unavailable",
        ),
        # Tool discovery is intentionally absent: listing it would require a
        # live connection and could expose tool argument schemas.
        "tools": [],
        "tool_inventory": "unknown",
    }


def capability_schema(profile_public: dict[str, Any], *, goals_available: bool, notifications_available: bool) -> dict[str, Any]:
    """Return v1 without reading commands, URLs, credentials, or tool inputs."""
    return {
        "schema_version": SCHEMA_VERSION,
        "read_only": True,
        "adapters": [
            {
                "id": "secretary-mcp-profile",
                "status": status(
                    installation="installed",
                    connection="unknown",
                    oauth="unknown",
                    execution="unknown",
                ),
            },
            {
                # There is no new cross-service request in discovery. The
                # mobile endpoint reserves the shared adapter identity and
                # reports its absent aggregate honestly.
                "id": "baryon-connector-catalog",
                "status": status(
                    installation="unknown",
                    connection="unknown",
                    oauth="unknown",
                    execution="unavailable",
                ),
            },
        ],
        "capabilities": [
            {
                "id": "assistant:conversation",
                "kind": "assistant_feature",
                "label": "대화와 정보 찾기",
                "source": "secretary",
                "status": status(installation="installed", connection="connected", oauth="not_applicable", execution="available"),
                "execution_policy": "auto",
            },
            {
                "id": "assistant:goals",
                "kind": "assistant_feature",
                "label": "백그라운드 목표 에이전트",
                "source": "secretary",
                "status": status(
                    installation="installed",
                    connection="connected" if goals_available else "not_connected",
                    oauth="not_applicable",
                    execution="available" if goals_available else "unavailable",
                ),
                "execution_policy": "confirm",
            },
            {
                "id": "assistant:notifications",
                "kind": "assistant_feature",
                "label": "휴대폰 알림",
                "source": "secretary",
                "status": status(
                    installation="installed",
                    connection="connected" if notifications_available else "not_connected",
                    oauth="not_applicable",
                    execution="available" if notifications_available else "unavailable",
                ),
                "execution_policy": "auto",
            },
            *[_mcp_capability(connection) for connection in profile_public.get("mcp", [])],
        ],
        "safety": [
            {"action": "auto", "label": "조회", "detail": "읽기 전용 도구만 바로 실행"},
            {"action": "confirm", "label": "확인", "detail": "메시지 전송, 파일 변경, 작업 위임 등은 음성 확인 후 실행"},
            {"action": "deny", "label": "차단", "detail": "강제 삭제·강제 푸시 같은 파괴적 명령은 실행하지 않음"},
        ],
    }
