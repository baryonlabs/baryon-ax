"""The Mac mini ChatGPT bridge (bridge/chatgpt_bridge.py) with a fake `codex`, over a real loopback socket."""

from __future__ import annotations

import asyncio
import json
import subprocess
import sys
import threading
import urllib.error
import urllib.request
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "bridge"))

import chatgpt_bridge as bridge_module  # noqa: E402
from chatgpt_bridge import Bridge, BridgeError, check_host, codex_command, flatten, make_handler  # noqa: E402

from secretary.llm_tiers import Tier, TierChain, http_post  # noqa: E402

KEY = "test-bridge-key"


class FakeCodex:
    def __init__(self, answer: str = "네, 알겠어요.", code: int = 0, stdout: str = "", error: Exception | None = None,
                 block: threading.Event | None = None) -> None:
        self.answer, self.code, self.stdout, self.error, self.block = answer, code, stdout, error, block
        self.calls: list[tuple[list[str], str]] = []

    def __call__(self, command: list[str], stdin: str, timeout: float):
        self.calls.append((command, stdin))
        if self.block is not None:
            self.block.wait(5)
        if self.error is not None:
            raise self.error
        if self.answer:
            Path(command[command.index("-o") + 1]).write_text(self.answer, encoding="utf-8")
        return self.code, self.stdout


def make(fake: FakeCodex, **kwargs) -> Bridge:
    return Bridge(api_key=KEY, codex="codex", runner=fake, **kwargs)


@pytest.fixture
def served():
    from http.server import ThreadingHTTPServer

    started = []

    def start(bridge: Bridge) -> str:
        server = ThreadingHTTPServer(("127.0.0.1", 0), make_handler(bridge))
        threading.Thread(target=server.serve_forever, daemon=True).start()
        started.append(server)
        return f"http://127.0.0.1:{server.server_address[1]}"

    yield start
    for server in started:
        server.shutdown()
        server.server_close()


def request(url: str, body: dict | None = None, key: str | None = KEY) -> tuple[int, dict]:
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method="POST" if body is not None else "GET",
                                 headers={"Content-Type": "application/json",
                                          **({"Authorization": f"Bearer {key}"} if key else {})})
    try:
        with urllib.request.urlopen(req, timeout=5) as response:
            return response.status, json.loads(response.read())
    except urllib.error.HTTPError as exc:
        return exc.code, json.loads(exc.read())


def test_flatten_keeps_roles_and_text_only() -> None:
    prompt = flatten([{"role": "system", "content": "짧게 답해"},
                      {"role": "user", "content": [{"type": "text", "text": "저녁 추천"},
                                                   {"type": "image_url", "image_url": {"url": "x"}}]}])
    assert "[system]\n짧게 답해" in prompt and "[user]\n저녁 추천" in prompt and "image_url" not in prompt
    for bad in (None, [], [{"role": "user", "content": ""}], ["text"]):
        with pytest.raises(BridgeError):
            flatten(bad)


def test_codex_runs_text_only_read_only_with_prompt_on_stdin() -> None:
    command = codex_command("codex", "/tmp/w", "/tmp/w/a.txt", "gpt-x", "low", ["shell_tool", "plugins"])
    assert command[:2] == ["codex", "exec"]
    for flag in ("--ephemeral", "--ignore-user-config", "--skip-git-repo-check", "--json"):
        assert flag in command
    assert command[command.index("-s") + 1] == "read-only"
    assert command[command.index("-C") + 1] == "/tmp/w"
    assert command[command.index("-m") + 1] == "gpt-x"
    assert ["--disable", "shell_tool"] == command[command.index("shell_tool") - 1:command.index("shell_tool") + 1]
    assert command[-1] == "-"  # the prompt never appears in argv


def test_default_disables_agent_features() -> None:
    fake = FakeCodex()
    make(fake).complete({"messages": [{"role": "user", "content": "hi"}]})
    command = fake.calls[0][0]
    disabled = {command[i + 1] for i, part in enumerate(command) if part == "--disable"}
    assert {"shell_tool", "browser_use", "computer_use", "plugins", "apps"} <= disabled


def test_refuses_all_interfaces_and_missing_host() -> None:
    for host in ("0.0.0.0", "::", ""):
        with pytest.raises(SystemExit):
            check_host(host)
    assert check_host("192.0.2.10") == "192.0.2.10"


def test_requires_an_api_key() -> None:
    with pytest.raises(ValueError):
        Bridge(api_key="", codex="codex")


def test_chat_completion_over_http(served) -> None:
    fake = FakeCodex("오늘은 김치찌개 어때요?")
    url = served(make(fake, model="gpt-test"))
    status, body = request(url + "/v1/chat/completions", {"messages": [{"role": "user", "content": "저녁 추천"}]})
    assert status == 200
    assert body["object"] == "chat.completion" and body["model"] == "gpt-test"
    assert body["choices"][0]["message"] == {"role": "assistant", "content": "오늘은 김치찌개 어때요?"}
    assert "저녁 추천" in fake.calls[0][1]


def test_auth_is_required_except_health(served) -> None:
    fake = FakeCodex()
    url = served(make(fake))
    assert request(url + "/v1/chat/completions", {"messages": []}, key=None)[0] == 401
    assert request(url + "/v1/chat/completions", {"messages": []}, key="wrong")[0] == 401
    assert request(url + "/v1/models", key="wrong")[0] == 401
    assert request(url + "/health", key=None) == (200, {"ok": True})
    assert fake.calls == []


def test_codex_failures_become_502_or_504(served) -> None:
    login_expired = json.dumps({"type": "turn.failed", "error": {"message": "access token could not be refreshed"}})
    cases = [
        (FakeCodex("", code=1, stdout=login_expired), 502, "upstream_error"),
        (FakeCodex(""), 502, "upstream_error"),                      # no answer written
        (FakeCodex(error=subprocess.TimeoutExpired("codex", 1)), 504, "timeout"),
        (FakeCodex(error=FileNotFoundError(2, "No such file")), 502, "codex_unavailable"),
    ]
    for fake, status, code in cases:
        url = served(make(fake))
        got, body = request(url + "/v1/chat/completions", {"messages": [{"role": "user", "content": "q"}]})
        assert (got, body["error"]["type"]) == (status, code)


def test_stream_and_bad_bodies_are_rejected(served) -> None:
    url = served(make(FakeCodex()))
    assert request(url + "/v1/chat/completions", {"messages": [{"role": "user", "content": "q"}], "stream": True})[0] == 400
    assert request(url + "/v1/chat/completions", {"messages": "nope"})[0] == 400
    assert request(url + "/v1/other", {"messages": []})[0] == 404


def test_busy_bridge_returns_429_so_the_caller_falls_through() -> None:
    gate = threading.Event()
    fake = FakeCodex(block=gate)
    bridge = make(fake, max_parallel=1)
    worker = threading.Thread(target=bridge.complete, args=({"messages": [{"role": "user", "content": "1"}]},))
    worker.start()
    while not fake.calls:
        pass
    with pytest.raises(BridgeError) as caught:
        bridge.complete({"messages": [{"role": "user", "content": "2"}]})
    assert caught.value.status == 429
    gate.set()
    worker.join()


def test_secretary_tier_chain_uses_the_bridge_and_falls_through_when_it_fails(served) -> None:
    """End to end over HTTP: tier 0 is the bridge; a failing bridge hands the turn to the next tier."""
    good = served(make(FakeCodex("ChatGPT 답")))
    failing = served(make(FakeCodex("", code=1)))
    fallback = served(make(FakeCodex("B300 답")))  # stands in for the next OpenAI-compatible tier

    chain = TierChain([Tier("chatgpt", good + "/v1", "", KEY, 5), Tier("b300", fallback + "/v1", "", KEY, 5)],
                      transport=http_post)
    assert asyncio.run(chain.complete([{"role": "user", "content": "q"}])).tier == "chatgpt"

    chain = TierChain([Tier("chatgpt", failing + "/v1", "", KEY, 5), Tier("b300", fallback + "/v1", "", KEY, 5)],
                      transport=http_post)
    answer = asyncio.run(chain.complete([{"role": "user", "content": "q"}]))
    assert (answer.tier, answer.text, answer.skipped) == ("b300", "B300 답", [("chatgpt", "http 502")])


def test_bridge_module_is_standard_library_only() -> None:
    source = Path(bridge_module.__file__).read_text()
    for name in ("fastapi", "httpx", "requests", "claude_agent_sdk", "auth.json"):
        assert name not in source
