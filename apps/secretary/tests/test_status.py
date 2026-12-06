"""GET /v1/status: the phone's "브레인" indicator. Which backend answers, how fast, and never a URL or key."""

from __future__ import annotations

import asyncio
import json

import pytest
from fastapi.testclient import TestClient

from secretary import server, status
from secretary.backends import Backend

from test_backends import B300, GPU, OPENROUTER, BackendClient, drain, failure, new_session

KEY = "status-test-key"


@pytest.fixture(autouse=True)
def clean() -> None:
    status.reset()
    BackendClient.made, BackendClient.behaviour = [], {}
    yield
    status.reset()


def probe_with(times: dict[str, int | None]):
    calls: list[str] = []

    async def probe(backend: Backend) -> int | None:
        calls.append(backend.name)
        return times.get(backend.name)
    return probe, calls


def test_first_reachable_backend_is_active_with_its_latency() -> None:
    probe, _ = probe_with({"b300": None, "4090": 7, "openrouter": 40})
    result = asyncio.run(status.report([B300, GPU, OPENROUTER], "sonnet", probe, now=1000.0))
    assert result["brain"] == {"state": "ok", "reason": "", "active": "4090", "model": "qwen3.5-27b-local",
                               "latency_ms": 7}
    assert [(b["name"], b["state"], b["latency_ms"]) for b in result["backends"]] == [
        ("b300", "down", None), ("4090", "ok", 7), ("openrouter", "ok", 40)]


def test_all_backends_down() -> None:
    probe, _ = probe_with({})
    result = asyncio.run(status.report([B300, GPU], "sonnet", probe, now=1000.0))
    assert result["brain"]["state"] == "down" and result["brain"]["reason"] == "all_backends_down"
    assert result["brain"]["active"] == ""


def test_probes_are_cached_for_a_few_seconds() -> None:
    probe, calls = probe_with({"b300": 3})

    async def run() -> None:
        await status.report([B300], "sonnet", probe, now=1000.0)
        await status.report([B300], "sonnet", probe, now=1000.0 + status.PROBE_TTL / 2)
        assert calls == ["b300"]
        await status.report([B300], "sonnet", probe, now=1000.0 + status.PROBE_TTL + 1)
        assert calls == ["b300", "b300"]
    asyncio.run(run())


def test_a_recent_failed_turn_marks_the_brain_down_until_one_succeeds() -> None:
    probe, _ = probe_with({"b300": 3})
    status.record_turn("b300", False, now=1000.0)
    result = asyncio.run(status.report([B300], "sonnet", probe, now=1010.0))
    assert result["brain"]["state"] == "down" and result["brain"]["reason"] == "last_turn_failed"
    assert result["brain"]["active"] == "b300"
    # Long ago: no longer held against the brain.
    later = asyncio.run(status.report([B300], "sonnet", probe, now=1000.0 + status.RECENT_FAILURE_SECONDS + 60))
    assert later["brain"]["state"] == "ok"
    status.record_turn("b300", True, 850, now=1020.0)
    assert asyncio.run(status.report([B300], "sonnet", probe, now=1030.0))["brain"]["state"] == "ok"


def test_without_backends_the_claude_sign_in_is_reported_from_the_last_turn() -> None:
    probe, calls = probe_with({})
    assert asyncio.run(status.report([], "sonnet", probe, now=1.0))["brain"]["state"] == "unknown"
    status.record_turn("claude", True, 600, now=2.0)
    result = asyncio.run(status.report([], "sonnet", probe, now=3.0))
    assert result["brain"]["state"] == "ok" and result["brain"]["active"] == "claude"
    assert result["last_turn"]["first_response_ms"] == 600
    assert calls == []


def test_sessions_record_which_backend_answered_and_when_all_failed() -> None:
    async def run() -> None:
        BackendClient.behaviour = {B300.base_url: failure("model not found")}
        session = new_session([B300, GPU])
        await session.start()
        await session.turn("안녕")
        await drain(session)
        turn = status.last_turn()
        assert turn["backend"] == "4090" and turn["ok"] is True and isinstance(turn["first_response_ms"], int)

        BackendClient.behaviour = {B300.base_url: failure("down"), GPU.base_url: failure("down")}
        broken = new_session([B300, GPU])
        await broken.start()
        await broken.turn("안녕")
        await drain(broken)
        assert status.last_turn()["ok"] is False
    asyncio.run(run())


def test_http_status_requires_the_key_and_never_returns_urls_or_keys(monkeypatch) -> None:
    monkeypatch.setattr(server, "API_KEY", KEY)
    monkeypatch.setenv("SECRETARY_B300_URL", "http://b300-host.internal:8021/v1")
    monkeypatch.setenv("SECRETARY_B300_MODEL", "baryon-ax-qwen")
    monkeypatch.setenv("SECRETARY_B300_KEY", "b300-secret-key")
    monkeypatch.setenv("SECRETARY_USE_OPENROUTER", "1")
    monkeypatch.setenv("OPENROUTER_API_KEY", "sk-or-secret")

    async def fake_connect(backend: Backend, timeout: float = 1.5) -> int | None:
        return 12 if backend.name == "openrouter" else None
    monkeypatch.setattr(status, "connect_ms", fake_connect)
    with TestClient(server.app) as client:
        assert client.get("/v1/status").status_code == 401
        response = client.get("/v1/status", headers={"Authorization": f"Bearer {KEY}"})
    assert response.status_code == 200
    body = response.json()
    assert body["brain"]["active"] == "openrouter" and body["brain"]["latency_ms"] == 12
    text = json.dumps(body)
    for secret in ("b300-host", "http", "b300-secret-key", "sk-or-secret", "openrouter.ai"):
        assert secret not in text


def test_tiers_mode_reports_the_chatgpt_tier_and_which_tier_answered(monkeypatch) -> None:
    monkeypatch.setattr(server, "API_KEY", KEY)
    monkeypatch.setattr(server, "BRAIN_MODE", "tiers")
    for name in ("SECRETARY_B300_URL", "SECRETARY_4090_URL", "SECRETARY_USE_OPENROUTER"):
        monkeypatch.delenv(name, raising=False)
    monkeypatch.setenv("SECRETARY_CHATGPT_URL", "http://bridge-host:8030/v1")
    monkeypatch.setenv("SECRETARY_CHATGPT_KEY", "bridge-secret")
    monkeypatch.setenv("SECRETARY_B300_URL", "http://b300-host:8021/v1")
    monkeypatch.setenv("SECRETARY_B300_MODEL", "baryon-ax-qwen")

    async def fake_connect(backend: Backend, timeout: float = 1.5) -> int | None:
        return 3 if backend.name == "chatgpt" else None
    monkeypatch.setattr(status, "connect_ms", fake_connect)

    class Answered:
        last_tier = "chatgpt"

    session = new_session([])
    session._client = Answered()
    status.record_turn(getattr(session._client, "last_tier", "") or session.backend_name, True, 2900)
    with TestClient(server.app) as client:
        body = client.get("/v1/status", headers={"Authorization": f"Bearer {KEY}"}).json()
    assert [b["name"] for b in body["backends"]][:2] == ["chatgpt", "b300"]
    assert body["brain"]["active"] == "chatgpt" and body["brain"]["state"] == "ok"
    assert body["last_turn"]["backend"] == "chatgpt"
    assert "bridge" not in json.dumps(body) and "secret" not in json.dumps(body)


def test_tier_client_remembers_the_tier_that_answered() -> None:
    from secretary.llm_tiers import TierAnswer
    from secretary.tier_brain import TierClient

    class Chain:
        async def complete(self, messages, max_tokens=None):
            return TierAnswer("네", "b300", "m", 0.1, [])

    async def run() -> None:
        client = TierClient({"system": ""}, Chain())
        await client.query("안녕")
        async for _ in client.receive_response():
            pass
        assert client.last_tier == "b300"
    asyncio.run(run())
