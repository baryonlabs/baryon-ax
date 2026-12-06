"""Goal agents: background workers the resident secretary starts from a conversation.

"로그인 버그 고쳐서 테스트까지 통과시켜 줘" becomes a goal. A goal agent works on it on its
own while the conversation goes on, several at once:

* each goal gets its own git worktree and branch (goal/<id>-...), so parallel agents never
  write over each other or over the checkout you are working in;
* it plans, does the work and checks it against the "done when" criteria, then reports;
* shell commands run in the Claude Code sandbox (writes stay in the worktree, network only to
  package registries) and file edits outside the worktree are refused. Nothing leaves the
  machine: no push, no PR, no mail. Publishing the result is a separate, spoken request to the
  secretary, which asks for confirmation as usual;
* when it is stuck it asks a question (status "needs_input"); the secretary relays it and
  passes the answer back;
* it runs on the same model backends as the conversation (backends.py: B300, 4090, OpenRouter),
  each pointed at through the CLI's own environment, so a stray ANTHROPIC_BASE_URL in the
  secretary's environment does not reach it. A backend that fails moves the goal to the next one;
  when every one fails, the goal is marked failed and the secretary says so.

Goals are kept in a JSON file, so the list survives restarts of the secretary.
"""

from __future__ import annotations

import asyncio
import json
import logging
import os
import re
import subprocess
import time
import uuid
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Any, Callable

from .backends import Backend, reachable
from .policy import DENY_BASH
from .sandbox import SandboxAdapter, SandboxPolicy, command_allowed, configured_adapter

logger = logging.getLogger("secretary.goals")

GOAL_PROMPT = """너는 목표 에이전트다. 사용자의 비서가 아래 목표를 너에게 맡겼고, 사용자는 지금 운전 중이라 너를 지켜보지 않는다.
목표: {goal}
완료 조건: {done_when}
작업 위치: {worktree} (브랜치 {branch}) — 이 안에서만 파일을 고친다.

일하는 방식:
1. 먼저 저장소를 살펴 짧게 계획한다(TodoWrite).
2. 작게 고치고, 테스트·빌드로 확인하며 반복한다. 완료 조건을 실제로 확인하기 전에는 끝났다고 하지 않는다.
3. 끝나면 이 브랜치에 커밋한다. push, PR, 메일, 배포는 하지 않는다(필요하면 최종 보고에 "push 필요"라고 쓴다).
4. 결정할 수 없는 일(요구가 모호함, 위험한 변경)은 ask_user 도구로 한 문장 질문을 하고 답을 기다린다.
5. 마지막 메시지는 비서가 사용자에게 읽어 줄 보고다: 한국어 2~3문장, 결과와 확인 방법(테스트 결과), 브랜치 이름. 마크다운 금지.
"""

ALWAYS_OK = {"Read", "Grep", "Glob", "LS", "TodoWrite", "ToolSearch", "WebSearch", "WebFetch", "NotebookRead"}
EDIT_TOOLS = {"Edit", "Write", "MultiEdit", "NotebookEdit"}
# Leaving the machine is the secretary's job, with a spoken yes. A goal agent never does it.
OUTWARD = re.compile(r"\bgit\s+push\b|\bgh\s+(?:pr|release|issue|repo)\s+(?:create|merge|edit|close|delete)|\bnpm\s+publish\b"
                     r"|\btwine\s+upload\b|\bdocker\s+push\b|\bssh\b|\bscp\b|\brsync\b.*:|\bcurl\b.*(?:-X\s*(?:POST|PUT|DELETE)|--data|-d\s)")
RESUME_NOTE = """
이전 모델이 이 목표를 하다가 멈췄다. 작업 공간에 이미 바뀐 내용이 있을 수 있으니 git status와 git log로 확인하고 이어서 하라.
"""
# The goal itself ran out of room: another backend would not do better.
FINAL_RESULTS = {"error_max_turns", "error_max_budget_usd"}
STATUSES = ("queued", "running", "needs_input", "done", "failed", "unavailable", "cancelled", "interrupted")


@dataclass
class Goal:
    id: str
    title: str
    goal: str
    done_when: str
    repo: str
    branch: str = ""
    worktree: str = ""
    status: str = "queued"
    steps: list[str] = field(default_factory=list)
    question: str = ""
    summary: str = ""
    cost_usd: float | None = None
    created: float = field(default_factory=time.time)
    updated: float = field(default_factory=time.time)
    number: int = 0  # #1, #2 … : how the owner and the secretary refer to it ("3번 어때?")

    def brief(self) -> dict:
        """What the secretary and the app need: no paths."""
        return {"id": self.id, "number": self.number, "title": self.title, "status": self.status,
                "step": self.steps[-1] if self.steps else "", "question": self.question, "summary": self.summary,
                "branch": self.branch, "created": self.created, "updated": self.updated}

    def detail(self) -> dict:
        """The app's page for one goal: the brief, what was asked and the recent steps."""
        return {**self.brief(), "goal": self.goal, "done_when": self.done_when, "steps": self.steps[-30:],
                "cost_usd": self.cost_usd}


def slug(text: str) -> str:
    ascii_words = re.sub(r"[^a-z0-9]+", "-", text.lower()).strip("-")
    return ascii_words[:24] or "work"


def goal_permission(goal: Goal, tool: str, tool_input: dict) -> tuple[str, str]:
    """allow | deny | ask, with a reason. Shell commands are also confined by the sandbox."""
    if tool in ALWAYS_OK or tool.endswith("__ask_user"):
        return "allow", ""
    if tool in EDIT_TOOLS:
        path = str(tool_input.get("file_path") or tool_input.get("notebook_path") or "")
        root = os.path.realpath(goal.worktree)
        target = os.path.realpath(path if os.path.isabs(path) else os.path.join(goal.worktree, path))
        if target == root or target.startswith(root + os.sep):
            return "allow", ""
        return "deny", "Edit files only inside your worktree."
    if tool == "Bash":
        command = str(tool_input.get("command", ""))
        if DENY_BASH.search(command):
            return "deny", "Destructive command refused."
        if OUTWARD.search(command):
            return "deny", "Goal agents never push, open PRs or send anything. Commit locally and say 'push 필요' in your report."
        return "allow", ""
    return "deny", f"{tool} is not available to goal agents."


class GoalManager:
    def __init__(self, state_dir: Path, client_factory: Callable[[Any], Any], notify: Callable[[Goal, str], None], *,
                 model: str = "sonnet", max_parallel: int = 3, options_factory: Callable[..., Any] | None = None,
                 make_worktree: Callable[[Goal], None] | None = None,
                 brain: Callable[[], dict] | None = None, sandbox: SandboxAdapter | None = None,
                 backends: Callable[[], list[Backend]] | None = None,
                 reach: Callable[[Backend], Any] = reachable) -> None:
        self.state_file = state_dir / "goals.json"
        self.client_factory = client_factory
        self.notify = notify  # (goal, event) -> None; event: started | step | needs_input | done | failed | cancelled
        self.model = model
        self.brain = brain  # () -> {"model", "effort", "fallback"}: the owner's choice in the app, read per goal
        self.sandbox = sandbox or configured_adapter()
        self.backends = backends  # () -> [Backend], read per goal like the conversation's (backends.py)
        self.reach = reach
        self.slots = asyncio.Semaphore(max_parallel)
        self.options_factory = options_factory or self._options
        self.make_worktree = make_worktree or self._make_worktree
        self.goals: dict[str, Goal] = {}
        self.tasks: dict[str, asyncio.Task] = {}
        self.answers: dict[str, asyncio.Future] = {}
        self._load()

    # --- persistence ------------------------------------------------------------------

    def _load(self) -> None:
        try:
            for raw in json.loads(self.state_file.read_text()):
                goal = Goal(**raw)
                if goal.status in ("queued", "running", "needs_input"):
                    goal.status = "interrupted"  # the secretary restarted; the worktree is still there
                self.goals[goal.id] = goal
        except (OSError, ValueError, TypeError):
            pass
        # Goals saved before numbering get numbers in the order they were started.
        unnumbered = sorted((goal for goal in self.goals.values() if not goal.number), key=lambda goal: goal.created)
        for goal in unnumbered:
            goal.number = self._next_number()

    def _save(self) -> None:
        self.state_file.parent.mkdir(parents=True, exist_ok=True)
        tmp = self.state_file.with_suffix(".tmp")
        tmp.write_text(json.dumps([asdict(goal) for goal in self.goals.values()], ensure_ascii=False, indent=1))
        tmp.replace(self.state_file)

    def _update(self, goal: Goal, event: str, **changes: Any) -> None:
        for key, value in changes.items():
            setattr(goal, key, value)
        goal.updated = time.time()
        self._save()
        try:
            self.notify(goal, event)
        except Exception:
            logger.exception("notify failed")

    def _next_number(self) -> int:
        return max((goal.number for goal in self.goals.values()), default=0) + 1

    def find(self, ref: str) -> Goal | None:
        """A goal by id, or by its number as the owner says it: "3", "#3", "3번"."""
        ref = str(ref).strip()
        if ref in self.goals:
            return self.goals[ref]
        digits = ref.lstrip("#").removesuffix("번").strip()
        if digits.isdigit():
            return next((goal for goal in self.goals.values() if goal.number == int(digits)), None)
        return None

    # --- the secretary's tools ----------------------------------------------------------

    def start(self, title: str, goal: str, done_when: str, repo: str) -> Goal:
        item = Goal(id=uuid.uuid4().hex[:6], title=title.strip()[:80], goal=goal.strip()[:2000],
                    done_when=(done_when.strip() or "요청한 변경이 동작하고 기존 테스트가 통과한다")[:500], repo=repo)
        item.branch = f"goal/{item.id}-{slug(title)}"
        item.number = self._next_number()
        self.goals[item.id] = item
        self._save()
        self.tasks[item.id] = asyncio.create_task(self._run(item))
        return item

    def list(self, active_only: bool = False) -> list[Goal]:
        goals = sorted(self.goals.values(), key=lambda goal: goal.created, reverse=True)
        return [goal for goal in goals if goal.status in ("queued", "running", "needs_input")] if active_only else goals[:10]

    def answer(self, goal_id: str, text: str) -> bool:
        found = self.find(goal_id)
        goal_id = found.id if found else goal_id
        future = self.answers.get(goal_id)
        if not future or future.done():
            return False
        future.set_result(text)
        return True

    def cancel(self, goal_id: str) -> bool:
        goal = self.find(goal_id)
        task = self.tasks.get(goal.id) if goal else None
        if not goal or goal.status not in ("queued", "running", "needs_input"):
            return False
        if task:
            task.cancel()
        self._update(goal, "cancelled", status="cancelled", question="")
        return True

    # --- running one goal ---------------------------------------------------------------

    async def _run(self, goal: Goal) -> None:
        try:
            await self._run_goal(goal)
        except asyncio.CancelledError:
            raise
        except Exception as error:  # never let a goal die without telling the owner
            logger.exception("goal %s failed", goal.id)
            if goal.status in ("queued", "running", "needs_input"):
                self._update(goal, "failed", status="failed", question="",
                             summary=f"실패했어요: {type(error).__name__}"[:300])

    async def _run_goal(self, goal: Goal) -> None:
        async with self.slots:  # at most max_parallel goal agents at once; the rest wait as "queued"
            if goal.status == "cancelled":
                return
            try:
                await asyncio.to_thread(self.make_worktree, goal)
            except Exception as error:
                self._update(goal, "failed", status="failed", summary=f"작업 공간을 만들지 못했어요: {error}"[:200])
                return
            # Check the OS/container boundary before creating an SDK process.
            # Policy checks alone never authorize host execution.
            policy = self._sandbox_policy(goal)
            available = self.sandbox.availability(policy)
            if not available.available:
                self._update(goal, "unavailable", status="unavailable",
                             summary=f"안전한 실행 샌드박스를 사용할 수 없어요: {available.reason}"[:300])
                return
            self._update(goal, "started", status="running")
            backends: list[Backend | None] = list(self.backends() if self.backends else []) or [None]
            failures: list[str] = []
            for index, backend in enumerate(backends):
                last = index == len(backends) - 1
                name = backend.name if backend else "claude"
                if backend is not None and not last and not await self.reach(backend):
                    logger.warning("goal %s model backend %s unreachable; trying the next one", goal.id, backend.public())
                    failures.append(f"{name}: 연결 안 됨")
                    self._update(goal, "step", steps=(goal.steps + [f"모델 {name} 연결 안 됨, 다음 모델로"])[-20:])
                    continue
                if backend is not None:
                    logger.info("goal %s model backend %s", goal.id, backend.public())
                kind, detail = await self._attempt(goal, policy, backend, last, resumed=bool(failures))
                if kind == "done":
                    return
                failures.append(f"{name}: {detail}")
                if kind == "final":
                    self._update(goal, "failed", status="failed", question="", summary=f"실패했어요: {detail}"[:300])
                    return
                logger.warning("goal %s model backend %s failed: %s", goal.id, name, detail[:300])
                step = f"모델 {name} 실패: {detail}"[:60] if last else f"모델 {name} 실패, 다음 모델로: {detail}"[:60]
                self._update(goal, "step", steps=(goal.steps + [step])[-20:])
            self._update(goal, "failed", status="failed", question="", summary=all_failed(failures))

    async def _attempt(self, goal: Goal, policy: SandboxPolicy, backend: Backend | None, last: bool,
                       resumed: bool) -> tuple[str, str]:
        """Run the goal once on one backend: ("done", ""), ("backend", why) when the model or the CLI failed
        and the next backend may do better, or ("final", why) when it would not (out of time or turns)."""
        text = ""
        client = None
        try:
            extra = {"backend": backend, "last": last} if backend is not None else {}
            client = self.client_factory(self.options_factory(goal, self._permission(goal), self._ask_tool(goal), **extra))
            await asyncio.wait_for(client.connect(), timeout=policy.limits.wall_seconds)
            prompt = GOAL_PROMPT.format(goal=goal.goal, done_when=goal.done_when, worktree=goal.worktree, branch=goal.branch)
            await client.query(prompt + (RESUME_NOTE if resumed else ""))
            error = ""

            async def receive() -> None:
                nonlocal text, error
                async for message in client.receive_response():
                    kind = type(message).__name__
                    if kind == "AssistantMessage":
                        if getattr(message, "error", None):
                            # The CLI reports an API failure (model missing, server down, quota) as a synthetic
                            # assistant message; it is not the goal's report.
                            said = " ".join(getattr(block, "text", "") for block in message.content).strip()
                            error = f"{message.error}: {said}" if said else str(message.error)
                            continue
                        for block in message.content:
                            name = type(block).__name__
                            if name == "TextBlock":
                                text = block.text[:policy.limits.output_bytes]
                            elif name == "ToolUseBlock" and block.name not in ("TodoWrite", "ToolSearch"):
                                step = describe_step(block.name, block.input or {})
                                self._update(goal, "step", steps=(goal.steps + [step])[-20:])
                    elif kind == "ResultMessage":
                        goal.cost_usd = getattr(message, "total_cost_usd", None)
                        if getattr(message, "is_error", False):
                            subtype = str(getattr(message, "subtype", "") or "")
                            reason = str(getattr(message, "result", "") or subtype or "agent error")
                            if subtype in FINAL_RESULTS:
                                raise FinalError(reason)
                            error = error or reason

            await asyncio.wait_for(receive(), timeout=policy.limits.wall_seconds)
            if error:
                return "backend", error[:300]
            self._update(goal, "done", status="done", question="", summary=re.sub(r"\s+", " ", text).strip()[:600])
            return "done", ""
        except asyncio.CancelledError:
            raise
        except asyncio.TimeoutError:
            return "final", "시간 제한을 넘었어요"
        except FinalError as error:
            return "final", str(error)
        except Exception as error:
            logger.exception("goal %s attempt failed", goal.id)
            return "backend", f"{type(error).__name__}: {error}"[:300]
        finally:
            if client is not None:
                try:
                    await client.disconnect()
                except Exception:
                    pass

    def _permission(self, goal: Goal):
        async def can_use_tool(tool: str, tool_input: dict, context: Any = None):
            from claude_agent_sdk import PermissionResultAllow, PermissionResultDeny

            action, reason = goal_permission(goal, tool, tool_input)
            if action == "allow" and tool == "Bash" and not command_allowed(str(tool_input.get("command", "")),
                                                                              self._sandbox_policy(goal)):
                action, reason = "deny", "Command is outside the sandbox command allow-list."
            logger.info("goal %s tool %s -> %s", goal.id, tool, action)
            return PermissionResultAllow() if action == "allow" else PermissionResultDeny(message=reason)
        return can_use_tool

    def _ask_tool(self, goal: Goal):
        """The ask_user tool: pause this goal until the user answers through the secretary."""
        async def ask(question: str) -> str:
            future: asyncio.Future = asyncio.get_running_loop().create_future()
            self.answers[goal.id] = future
            self._update(goal, "needs_input", status="needs_input", question=question.strip()[:300])
            try:
                answer = await asyncio.wait_for(future, 3600)
            except asyncio.TimeoutError:
                answer = "(사용자가 한 시간 동안 답하지 않았다. 가장 안전한 선택으로 진행하거나 멈추고 보고하라.)"
            finally:
                self.answers.pop(goal.id, None)
            self._update(goal, "step", status="running", question="", steps=(goal.steps + [f"답을 받음: {answer[:40]}"])[-20:])
            return answer
        return ask

    def _options(self, goal: Goal, can_use_tool, ask, backend: Backend | None = None, last: bool = True):
        from claude_agent_sdk import ClaudeAgentOptions, create_sdk_mcp_server, tool

        @tool("ask_user", "Ask the user one short question (they answer by voice through the secretary). Waits for the answer.",
              {"question": str})
        async def ask_user(args: dict) -> dict:
            return {"content": [{"type": "text", "text": await ask(str(args.get("question", "")))}]}

        git_dir = subprocess.run(["git", "-C", goal.repo, "rev-parse", "--git-common-dir"], capture_output=True,
                                 text=True).stdout.strip()
        git_dir = git_dir if os.path.isabs(git_dir) else os.path.join(goal.repo, git_dir)
        choice = self.brain() if self.brain else {"model": self.model, "effort": None, "fallback": None}
        env: dict[str, str] = {}
        if backend is not None:
            # As in the conversation: Claude aliases, effort and the Claude fallback mean nothing to the
            # backend's model, and its environment overrides whatever the secretary inherited.
            choice = {"model": backend.model, "effort": None, "fallback": None}
            env = backend.env(last=last)
        return ClaudeAgentOptions(
            model=choice["model"],
            effort=choice["effort"],
            fallback_model=choice["fallback"],
            env=env,
            cwd=goal.worktree,
            add_dirs=[git_dir],  # commits write into the main repository's .git
            setting_sources=[],
            can_use_tool=can_use_tool,
            mcp_servers={"goal": create_sdk_mcp_server("goal", tools=[ask_user])},
            sandbox=self.sandbox.sdk_settings(self._sandbox_policy(goal)),
            max_buffer_size=self._sandbox_policy(goal).limits.output_bytes,
            system_prompt={"type": "preset", "preset": "claude_code"},
            max_turns=200,
        )

    @staticmethod
    def _sandbox_policy(goal: Goal) -> SandboxPolicy:
        git_dir = subprocess.run(["git", "-C", goal.repo, "rev-parse", "--git-common-dir"], capture_output=True,
                                 text=True).stdout.strip()
        git_dir = git_dir if os.path.isabs(git_dir) else os.path.join(goal.repo, git_dir)
        return SandboxPolicy(workspace=Path(goal.worktree).resolve(), git_metadata=Path(git_dir).resolve())

    @staticmethod
    def _make_worktree(goal: Goal) -> None:
        repo = Path(goal.repo)
        if not (repo / ".git").exists():
            raise RuntimeError(f"{repo.name} is not a git repository")
        base = repo.parent / ".baryon-goals"
        base.mkdir(exist_ok=True)
        goal.worktree = str(base / f"{repo.name}-{goal.id}")
        subprocess.run(["git", "-C", str(repo), "worktree", "add", "-b", goal.branch, goal.worktree, "HEAD"],
                       check=True, capture_output=True, text=True)


class FinalError(Exception):
    """The goal failed in a way another backend would not fix."""


def all_failed(failures: list[str]) -> str:
    """What the owner hears when no backend could run the goal: short, with the backends' names. The errors
    themselves are in the goal's steps and the log, not read aloud."""
    names = ", ".join(item.split(":", 1)[0] for item in failures)
    return f"모델 서버가 모두 응답하지 않아 작업하지 못했어요({names}). 잠시 후 다시 맡겨 주세요."[:300]


def describe_step(tool: str, tool_input: dict) -> str:
    """A short Korean line for the app's progress view."""
    if tool in ("Edit", "Write", "MultiEdit"):
        return f"{Path(str(tool_input.get('file_path', ''))).name} 수정"
    if tool == "Read":
        return f"{Path(str(tool_input.get('file_path', ''))).name} 읽기"
    if tool in ("Grep", "Glob"):
        return "코드 찾기"
    if tool == "Bash":
        command = str(tool_input.get("description") or tool_input.get("command", ""))
        return ("명령: " + command)[:60]
    if tool.endswith("__ask_user"):
        return "사용자에게 질문"
    return tool.rsplit("__", 1)[-1]
