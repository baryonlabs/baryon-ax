"""Model backends (B300 -> 4090 -> OpenRouter) and what the caller hears when the model fails.

The Claude CLI reports an API failure (model missing, server down, a model without tool support)
as a synthetic AssistantMessage with `error` set and an `is_error` ResultMessage, without streaming
any text. Before this, the caller heard "확인할게요" and then nothing."""

from __future__ import annotations

import asyncio

from secretary.backends import Backend, backends_from_env, normalize_base_url
from secretary.session import Session


class StreamEvent:
    def __init__(self, text: str) -> None:
        self.event = {"type": "content_block_delta", "delta": {"type": "text_delta", "text": text}}


class TextBlock:
    def __init__(self, text: str) -> None:
        self.text = text


class AssistantMessage:
    def __init__(self, *blocks, error: str | None = None) -> None:
        self.content, self.error = list(blocks), error


class ResultMessage:
    def __init__(self, is_error: bool = False) -> None:
        self.is_error, self.subtype, self.result, self.total_cost_usd = is_error, "success", "", 0.0


def failure(text: str, error: str = "server_error") -> list:
    return [AssistantMessage(TextBlock(text), error=error), ResultMessage(is_error=True)]


class BackendClient:
    """Answers depending on the backend its options point at (options["env"]["ANTHROPIC_BASE_URL"])."""

    behaviour: dict[str, list] = {}
    made: list["BackendClient"] = []

    def __init__(self, options: dict) -> None:
        self.base_url = (options.get("env") or {}).get("ANTHROPIC_BASE_URL", "claude")
        self.options = options
        self.queries: list[str] = []
        self.connected = False
        BackendClient.made.append(self)

    async def connect(self) -> None:
        self.connected = True

    async def disconnect(self) -> None:
        self.connected = False

    async def query(self, text: str) -> None:
        self.queries.append(text)

    async def interrupt(self) -> None:
        pass

    async def receive_response(self):
        script = self.behaviour.get(self.base_url, [StreamEvent(f"{self.base_url} 답"), ResultMessage()])
        for step in script:
            if isinstance(step, Exception):
                raise step
            yield step


def options(can_use_tool, **kwargs) -> dict:
    return {"can_use_tool": can_use_tool, **kwargs}


B300 = Backend("b300", "http://b300:8021", "baryon-ax-qwen")
GPU = Backend("4090", "http://gpu:11434", "qwen3.5-27b-local")
OPENROUTER = Backend("openrouter", "https://openrouter.ai/api", "anthropic/claude-sonnet-4.6", "or-key")


def new_session(backends: list[Backend], up: set[str] | None = None) -> Session:
    async def reach(backend: Backend) -> bool:
        return up is None or backend.name in up
    return Session(BackendClient, owner="me", cwd=".", model="sonnet", mcp_names=[], options_factory=options,
                   backends=backends, reach=reach, effort="high", fallback="opus")


async def drain(session: Session, timeout: float = 2.0) -> list[dict]:
    events: list[dict] = []
    while True:
        event = await asyncio.wait_for(session.events.get(), timeout)
        events.append(event)
        if event["type"] == "done":
            return events


def spoken(events: list[dict]) -> str:
    return "".join(event.get("delta", "") for event in events if event["type"] == "text")


def setup_function() -> None:
    BackendClient.behaviour = {}
    BackendClient.made = []


# --- configuration ------------------------------------------------------------------------

def test_backends_follow_b300_4090_openrouter_order() -> None:
    found = backends_from_env({
        "SECRETARY_USE_OPENROUTER": "1", "OPENROUTER_API_KEY": "or-key",
        "SECRETARY_4090_URL": "http://gpu:11434/v1", "SECRETARY_4090_MODEL": "qwen-local",
        "SECRETARY_B300_URL": "http://b300:8021/v1/", "SECRETARY_B300_MODEL": "baryon-ax-qwen",
    })
    assert [backend.name for backend in found] == ["b300", "4090", "openrouter"]
    assert found[0].base_url == "http://b300:8021"  # the CLI appends /v1/messages itself
    assert found[2].base_url == "https://openrouter.ai/api"
    assert found[2].model == "anthropic/claude-sonnet-4.6"


def test_no_backends_configured_keeps_the_claude_sign_in() -> None:
    assert backends_from_env({}) == []
    assert backends_from_env({"SECRETARY_USE_OPENROUTER": "1"}) == []  # no key, no OpenRouter
    assert backends_from_env({"SECRETARY_B300_URL": "http://b300:8021/v1"}) == []  # no model


def test_backend_env_points_the_cli_at_the_backend() -> None:
    env = OPENROUTER.env(last=True)
    assert env["ANTHROPIC_BASE_URL"] == "https://openrouter.ai/api"
    assert env["ANTHROPIC_AUTH_TOKEN"] == "or-key"
    assert env["ANTHROPIC_API_KEY"] == ""
    assert env["ANTHROPIC_SMALL_FAST_MODEL"] == "anthropic/claude-sonnet-4.6"
    assert B300.env(last=False)["CLAUDE_CODE_MAX_RETRIES"] == "0"  # fail fast, then fall through
    assert "or-key" not in OPENROUTER.public()


def test_normalize_base_url() -> None:
    assert normalize_base_url("https://openrouter.ai/api/v1") == "https://openrouter.ai/api"
    assert normalize_base_url("http://h:1/") == "http://h:1"


# --- falling through ----------------------------------------------------------------------

def test_model_error_falls_through_b300_then_4090_to_openrouter() -> None:
    async def run() -> None:
        BackendClient.behaviour = {
            B300.base_url: failure("API Error: Connection refused (ECONNREFUSED)"),
            GPU.base_url: failure("API Error: 400 qwen3.5-27b-local does not support tools", error="unknown"),
        }
        session = new_session([B300, GPU, OPENROUTER])
        await session.start()
        await session.turn("너는 누구야?")
        events = await drain(session)
        assert spoken(events) == f"{OPENROUTER.base_url} 답"
        assert not [event for event in events if event["type"] == "error"]
        assert [event["type"] for event in events].count("done") == 1
        assert [client.base_url for client in BackendClient.made] == [B300.base_url, GPU.base_url, OPENROUTER.base_url]
        assert all(client.queries == ["너는 누구야?"] for client in BackendClient.made)  # the same request, re-asked
        assert not BackendClient.made[0].connected and not BackendClient.made[1].connected
        assert session.backend_name == "openrouter"
        # The next turn stays on the backend that worked.
        await session.turn("고마워")
        await drain(session)
        assert len(BackendClient.made) == 3 and BackendClient.made[2].queries[-1] == "고마워"
    asyncio.run(run())


def test_backend_options_replace_claude_model_effort_and_fallback() -> None:
    async def run() -> None:
        session = new_session([B300, OPENROUTER])
        await session.start()
        made = BackendClient.made[0].options
        assert made["model"] == "baryon-ax-qwen"
        assert "effort" not in made and "fallback" not in made
        assert made["env"]["CLAUDE_CODE_MAX_RETRIES"] == "0"
    asyncio.run(run())


def test_unreachable_backend_is_skipped_at_start() -> None:
    async def run() -> None:
        session = new_session([B300, GPU, OPENROUTER], up={"4090", "openrouter"})
        await session.start()
        assert session.backend_name == "4090"
        assert BackendClient.made[-1].connected and BackendClient.made[-1].base_url == GPU.base_url
    asyncio.run(run())


def test_a_crashing_backend_also_falls_through() -> None:
    async def run() -> None:
        BackendClient.behaviour = {B300.base_url: [RuntimeError("CLI exited")]}
        session = new_session([B300, OPENROUTER])
        await session.start()
        await session.turn("안녕")
        events = await drain(session)
        assert spoken(events) == f"{OPENROUTER.base_url} 답"
    asyncio.run(run())


# --- nothing left: say so instead of going silent ---------------------------------------

def test_model_error_without_backends_is_spoken_as_an_error() -> None:
    async def run() -> None:
        BackendClient.behaviour = {"claude": failure("There's an issue with the selected model", "model_not_found")}
        session = new_session([])
        await session.start()
        await session.turn("너는 누구야?")
        events = await drain(session)
        kinds = [event["type"] for event in events]
        assert "error" in kinds and kinds[-1] == "done" and kinds.count("done") == 1
        error = next(event for event in events if event["type"] == "error")
        assert "모델" in error["message"]
    asyncio.run(run())


def test_every_backend_failing_ends_with_one_error_and_one_done() -> None:
    async def run() -> None:
        BackendClient.behaviour = {B300.base_url: failure("down"), OPENROUTER.base_url: failure("quota", "rate_limit")}
        session = new_session([B300, OPENROUTER])
        await session.start()
        await session.turn("안녕")
        events = await drain(session)
        kinds = [event["type"] for event in events]
        assert kinds.count("error") == 1 and kinds.count("done") == 1 and kinds[-1] == "done"
        await asyncio.wait_for(session._task, 2)  # done is emitted just before the turn winds down
        assert not session.busy
    asyncio.run(run())


def test_error_after_speaking_is_not_retried_on_another_backend() -> None:
    async def run() -> None:
        BackendClient.behaviour = {B300.base_url: [StreamEvent("반쯤 말하다"), ResultMessage(is_error=True)]}
        session = new_session([B300, OPENROUTER])
        await session.start()
        await session.turn("길게 설명해 줘")
        events = await drain(session)
        assert spoken(events) == "반쯤 말하다"
        assert len(BackendClient.made) == 1  # said something already: asking again would repeat it
        assert [event["type"] for event in events].count("error") == 1
    asyncio.run(run())
