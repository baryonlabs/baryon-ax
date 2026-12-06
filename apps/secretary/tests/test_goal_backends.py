"""Goal agents run on the conversation's model backends: B300, then 4090, then OpenRouter (fake CLIs)."""

from __future__ import annotations

import asyncio
import os

from secretary import server
from secretary.backends import Backend
from secretary.goals import RESUME_NOTE, Goal, GoalManager
from secretary.sandbox import SandboxAvailability


class TextBlock:
    def __init__(self, text: str) -> None:
        self.text = text


class ToolUseBlock:
    def __init__(self, name: str, tool_input: dict) -> None:
        self.name, self.input, self.id = name, tool_input, f"tu-{name}"


class AssistantMessage:
    def __init__(self, *blocks, error: str | None = None) -> None:
        self.content, self.error = list(blocks), error


class ResultMessage:
    def __init__(self, is_error: bool = False, subtype: str = "success", result: str = "") -> None:
        self.is_error, self.subtype, self.result, self.total_cost_usd = is_error, subtype, result, 0.0


def model_not_found() -> list:
    """What the CLI says when the backend does not know the model (the production failure)."""
    return [AssistantMessage(TextBlock("API Error: 404 model_not_found"), error="invalid_request"),
            ResultMessage(is_error=True, subtype="success", result="API Error: 404 model_not_found")]


def works(base_url: str) -> list:
    return [AssistantMessage(ToolUseBlock("Edit", {"file_path": "/w/app.py"})),
            AssistantMessage(TextBlock(f"{base_url}에서 고쳤어요. 테스트 통과.")), ResultMessage()]


class GoalCLI:
    """A goal agent whose behaviour depends on the backend its options point at."""

    behaviour: dict[str, list] = {}
    made: list["GoalCLI"] = []

    def __init__(self, options: dict) -> None:
        backend = options.get("backend")
        self.base_url = backend.base_url if backend else "claude"
        self.options = options
        self.prompts: list[str] = []
        self.connected = False
        GoalCLI.made.append(self)

    async def connect(self) -> None:
        self.connected = True

    async def disconnect(self) -> None:
        self.connected = False

    async def query(self, prompt: str) -> None:
        self.prompts.append(prompt)

    async def receive_response(self):
        for step in self.behaviour.get(self.base_url, works(self.base_url)):
            if isinstance(step, Exception):
                raise step
            yield step


class TestSandbox:
    def availability(self, policy):
        return SandboxAvailability(True)

    def sdk_settings(self, policy):
        return {"enabled": True}


B300 = Backend("b300", "http://b300:8021", "baryon-ax-qwen")
GPU = Backend("4090", "http://gpu:11434", "qwen-local")
OPENROUTER = Backend("openrouter", "https://openrouter.ai/api", "anthropic/claude-sonnet-4.6", "or-key")


def setup_function() -> None:
    GoalCLI.behaviour = {}
    GoalCLI.made = []


def manager(tmp_path, events: list, backends: list[Backend], up: set[str] | None = None, **kwargs) -> GoalManager:
    def make_worktree(goal: Goal) -> None:
        goal.worktree = str(tmp_path / f"wt-{goal.id}")

    async def reach(backend: Backend) -> bool:
        return up is None or backend.name in up

    kwargs.setdefault("options_factory", lambda goal, can_use_tool, ask, **extra: {"ask": ask, **extra})
    return GoalManager(tmp_path / "state", GoalCLI, lambda goal, event: events.append((event, goal.status, goal.summary)),
                       make_worktree=make_worktree, sandbox=TestSandbox(), backends=lambda: list(backends),
                       reach=reach, **kwargs)


async def finished(goal: Goal, timeout: float = 3.0) -> None:
    deadline = asyncio.get_running_loop().time() + timeout
    while goal.status in ("queued", "running", "needs_input"):
        assert asyncio.get_running_loop().time() < deadline, "goal did not finish"
        await asyncio.sleep(0.01)


def test_goal_runs_on_the_first_backend_with_its_environment(tmp_path) -> None:
    async def run() -> None:
        events: list = []
        goals = manager(tmp_path, events, [B300, GPU, OPENROUTER])
        goal = goals.start("로그인", "고쳐", "", str(tmp_path))
        await finished(goal)
        assert goal.status == "done" and B300.base_url in goal.summary
        assert [cli.base_url for cli in GoalCLI.made] == [B300.base_url]
        assert GoalCLI.made[0].options["last"] is False
    asyncio.run(run())


def test_goal_falls_through_b300_then_4090_to_openrouter(tmp_path) -> None:
    async def run() -> None:
        GoalCLI.behaviour = {B300.base_url: model_not_found(), GPU.base_url: [RuntimeError("CLI exited with code 1")]}
        events: list = []
        goals = manager(tmp_path, events, [B300, GPU, OPENROUTER])
        goal = goals.start("로그인", "고쳐", "", str(tmp_path))
        await finished(goal)
        assert goal.status == "done" and OPENROUTER.base_url in goal.summary
        assert [cli.base_url for cli in GoalCLI.made] == [B300.base_url, GPU.base_url, OPENROUTER.base_url]
        assert [cli.options["last"] for cli in GoalCLI.made] == [False, False, True]
        assert not any(cli.connected for cli in GoalCLI.made)  # every attempt is disconnected
        assert RESUME_NOTE not in GoalCLI.made[0].prompts[0] and RESUME_NOTE in GoalCLI.made[2].prompts[0]
        assert any("b300" in step for step in goal.steps) and any("4090" in step for step in goal.steps)
        assert "model_not_found" not in goal.summary  # the model error is not the goal's report
    asyncio.run(run())


def test_unreachable_backend_is_skipped(tmp_path) -> None:
    async def run() -> None:
        goals = manager(tmp_path, [], [B300, GPU, OPENROUTER], up={"openrouter"})
        goal = goals.start("로그인", "고쳐", "", str(tmp_path))
        await finished(goal)
        assert goal.status == "done"
        assert [cli.base_url for cli in GoalCLI.made] == [OPENROUTER.base_url]
    asyncio.run(run())


def test_every_backend_failing_tells_the_owner(tmp_path) -> None:
    async def run() -> None:
        GoalCLI.behaviour = {B300.base_url: model_not_found(), OPENROUTER.base_url: model_not_found()}
        events: list = []
        goals = manager(tmp_path, events, [B300, OPENROUTER])
        goal = goals.start("로그인", "고쳐", "", str(tmp_path))
        await finished(goal)
        assert goal.status == "failed"
        assert events[-1][:2] == ("failed", "failed")
        assert "b300" in goal.summary and "openrouter" in goal.summary and "다시" in goal.summary
        spoken = server.GOAL_SPOKEN["failed"].format(**goal.brief())
        assert "실패했어요" in spoken and "모델 서버" in spoken
    asyncio.run(run())


def test_without_backends_a_model_error_fails_the_goal_instead_of_reporting_it(tmp_path) -> None:
    async def run() -> None:
        GoalCLI.behaviour = {"claude": model_not_found()}
        goals = manager(tmp_path, [], [])
        goal = goals.start("로그인", "고쳐", "", str(tmp_path))
        await finished(goal)
        assert goal.status == "failed" and "claude" in goal.summary
        assert "backend" not in GoalCLI.made[0].options  # no backend: the workstation's Claude sign-in
    asyncio.run(run())


def test_running_out_of_turns_is_not_retried_on_another_backend(tmp_path) -> None:
    async def run() -> None:
        GoalCLI.behaviour = {B300.base_url: [AssistantMessage(ToolUseBlock("Edit", {"file_path": "/w/a.py"})),
                                             ResultMessage(is_error=True, subtype="error_max_turns")]}
        goals = manager(tmp_path, [], [B300, OPENROUTER])
        goal = goals.start("로그인", "고쳐", "", str(tmp_path))
        await finished(goal)
        assert goal.status == "failed" and "error_max_turns" in goal.summary
        assert len(GoalCLI.made) == 1
    asyncio.run(run())


def test_a_crash_before_the_agent_starts_is_reported_not_silent(tmp_path) -> None:
    def broken(goal, can_use_tool, ask, **extra):
        raise OSError("git not found")

    async def run() -> None:
        events: list = []
        goals = manager(tmp_path, events, [B300], options_factory=broken)
        goal = goals.start("로그인", "고쳐", "", str(tmp_path))
        await finished(goal)
        assert goal.status == "failed" and events[-1][0] == "failed"
    asyncio.run(run())


def test_real_options_point_the_goal_cli_at_the_backend_over_a_stray_env(tmp_path, monkeypatch) -> None:
    """The production failure: the secretary inherited ANTHROPIC_BASE_URL=https://openrouter.ai/api/v1 and a
    Claude model alias, so goal agents asked OpenRouter for a model it does not have."""
    monkeypatch.setenv("ANTHROPIC_BASE_URL", "https://openrouter.ai/api/v1")
    monkeypatch.setenv("ANTHROPIC_API_KEY", "stray-key")
    monkeypatch.setenv("ANTHROPIC_MODEL", "anthropic/claude-sonnet-4.6")
    goals = GoalManager(tmp_path / "state", GoalCLI, lambda goal, event: None, sandbox=TestSandbox(),
                        brain=lambda: {"model": "sonnet", "effort": "high", "fallback": "opus"})
    goal = Goal(id="g", title="t", goal="g", done_when="d", repo=str(tmp_path), worktree=str(tmp_path / "wt"))
    options = goals._options(goal, goals._permission(goal), goals._ask_tool(goal), backend=B300, last=False)
    assert options.model == "baryon-ax-qwen" and options.effort is None and options.fallback_model is None
    # The SDK starts the CLI with {**os.environ, **options.env}: the backend wins over the stray values.
    process_env = {**os.environ, **options.env}
    assert process_env["ANTHROPIC_BASE_URL"] == B300.base_url
    assert process_env["ANTHROPIC_API_KEY"] == ""
    assert process_env["ANTHROPIC_MODEL"] == "baryon-ax-qwen"
    assert process_env["CLAUDE_CODE_MAX_RETRIES"] == "0"
    # Without a backend the goal keeps the owner's brain choice and adds nothing to the environment.
    plain = goals._options(goal, goals._permission(goal), goals._ask_tool(goal))
    assert plain.model == "sonnet" and plain.env == {}
