"""Voice secretary service.

Runs on the operator's workstation (where Claude Code and its MCP connections are
signed in) and is reached only by the Baryon AX API, which authenticates the owner.

    POST   /v1/sessions                     start a conversation      -> {id}
    POST   /v1/sessions/{id}/turn           one utterance {text}      -> {used: answer|confirm|queued|interrupt}
    GET    /v1/sessions/{id}/events         server-sent events the voice client speaks
    POST   /v1/sessions/{id}/interrupt      barge-in: stop the current answer
    DELETE /v1/sessions/{id}
    GET    /v1/profile                      about me, how to work for me, memories, MCP on/off (profile.py)
    GET    /v1/capabilities                 safe, read-only inventory for the phone settings screen
    PUT    /v1/profile                      {about?, usage?, mcp?: [names]}
    POST   /v1/memories                     {text}                    -> the new memory
    DELETE /v1/memories/{id}
    GET    /v1/notifications                waiting and unacknowledged phone notifications (notify.py)
    POST   /v1/notifications                {title, text?, when?, alarm?}: ring the phone now or later
    DELETE /v1/notifications/{id}           cancel one
    POST   /v1/notifications/{id}/ack       the phone showed it
    GET    /v1/notifications/stream         server-sent events the phone gateway passes to the app
    GET    /v1/status                       brain status for the phone: which model backend answers (status.py)
    GET    /health

Environment:
    SECRETARY_API_KEY      required bearer key (the Baryon AX API holds it)
    SECRETARY_CWD          working directory, e.g. the repository you code in
    SECRETARY_MODEL        Claude model alias (default sonnet), used until the owner picks a brain in the app
    SECRETARY_MCP          comma-separated MCP server names to import from ~/.claude.json
                           (for example dureclaw,baryon-todo,kb-baryon); the first default of the
                           profile's MCP list, which the owner then changes from the app
    SECRETARY_MAX_SESSIONS concurrent conversations (default 2)
    SECRETARY_IDLE_SECONDS close idle conversations after this long (default 900)
    SECRETARY_LOG_TEXT     1 to also log what was said (off by default; logs.py)
    SECRETARY_B300_URL/_MODEL, SECRETARY_4090_URL/_MODEL, SECRETARY_USE_OPENROUTER=1 + OPENROUTER_API_KEY
                           model backends for the conversation and the goal agents, tried in that order
                           (backends.py); each overrides any ANTHROPIC_BASE_URL inherited from this environment
    SECRETARY_BRAIN        "tiers" for the opt-in text-only conversation over the model tiers (tier_brain.py);
                           unset keeps the Claude Agent SDK conversation with tools and MCP
"""

from __future__ import annotations

import asyncio
import hmac
import json
import logging
import os
import time
from contextlib import asynccontextmanager
from pathlib import Path
from typing import Any, Callable

from fastapi import FastAPI, Header, HTTPException, Request
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse, StreamingResponse
from pydantic import BaseModel, Field

from . import logs
from .capabilities import capability_schema
from .execution_broker import ExecutionBroker, Operation
from .execution_routes import make_router
from .backends import Backend, backends_from_env
from .llm_tiers import tiers_from_env
from .goals import Goal, GoalManager
from .notify import Notifier, public
from .profile import Profile
from . import status as brain_status
from .session import Session
from .contracts import CallerIdentity, error as contract_error

logs.setup(os.getenv("LOG_LEVEL", "INFO"))
logger = logging.getLogger("secretary")

API_KEY = os.getenv("SECRETARY_API_KEY", "")
CWD = os.getenv("SECRETARY_CWD", os.getcwd())
MODEL = os.getenv("SECRETARY_MODEL", "sonnet")
MCP_NAMES = [name.strip() for name in os.getenv("SECRETARY_MCP", "").split(",") if name.strip()]
MAX_SESSIONS = int(os.getenv("SECRETARY_MAX_SESSIONS", "2"))
IDLE_SECONDS = float(os.getenv("SECRETARY_IDLE_SECONDS", "900"))
HEARTBEAT_SECONDS = 15.0
STATE_DIR = Path(os.getenv("SECRETARY_STATE_DIR", str(Path.home() / ".baryon-secretary")))
MAX_GOALS = int(os.getenv("SECRETARY_MAX_GOALS", "3"))

sessions: dict[str, Session] = {}


def default_client_factory(options: Any) -> Any:
    from claude_agent_sdk import ClaudeSDKClient

    return ClaudeSDKClient(options=options)


client_factory: Callable[[Any], Any] = default_client_factory
session_kwargs: dict[str, Any] = {}

# SECRETARY_BRAIN=tiers: opt-in text-only conversation over ChatGPT -> B300 -> 4090 -> OpenRouter
# (tier_brain.py, llm_tiers.py). No tools, MCP or goal agents in that mode; unset keeps the Claude Agent SDK.
BRAIN_MODE = "tiers" if os.getenv("SECRETARY_BRAIN", "").strip().lower() == "tiers" else "claude"
if BRAIN_MODE == "tiers":
    from .tier_brain import tier_client_factory, tier_options

    client_factory = tier_client_factory()
    session_kwargs = {"options_factory": tier_options}
goal_manager: GoalManager | None = None
profile: Profile | None = None
notifier: Notifier | None = None
execution_broker = ExecutionBroker()

GOAL_SPOKEN = {
    "done": "{number}번 '{title}' 작업이 끝났어요. 보고: {summary}",
    "failed": "{number}번 '{title}' 작업이 실패했어요. {summary}",
    "unavailable": "{number}번 '{title}' 작업을 시작하지 않았어요. {summary}",
    "needs_input": "{number}번 '{title}' 에이전트가 물어봐요: {question}",
}


def on_goal(goal: Goal, event: str) -> None:
    """Show every change on the app's screen; say the ones that need the user (done, failed, a question)."""
    for session in list(sessions.values()):
        if session.closed:
            continue
        session.emit({"type": "task", "id": goal.id, "number": goal.number, "tool": "goal", "to": "목표 에이전트",
                      "summary": goal.title,
                      "status": goal.status, "step": goal.steps[-1] if goal.steps else "", "question": goal.question})
        if event in GOAL_SPOKEN:
            session.notify(GOAL_SPOKEN[event].format(**goal.brief()))


async def reap_idle() -> None:
    while True:
        await asyncio.sleep(30)
        now = time.time()
        for session_id, session in list(sessions.items()):
            if not session.busy and now - session.last_active > IDLE_SECONDS:
                sessions.pop(session_id, None)
                await session.close()
                logger.info("closed idle session %s", session_id)


@asynccontextmanager
async def lifespan(_: FastAPI):
    global goal_manager, profile, notifier, execution_broker
    if profile is None:
        profile = Profile(STATE_DIR, MCP_NAMES)
    if notifier is None:
        notifier = Notifier(STATE_DIR)
    if not execution_broker.operations:
        async def notify_owner(arguments: dict[str, Any]) -> dict:
            item = get_notifier().add(arguments["title"], arguments.get("text", ""), arguments.get("when"),
                                      arguments.get("alarm", False), source="execution-broker")
            return {"notification_id": item["id"]}
        execution_broker.register(Operation(
            "phone.notify",
            {"title": {"type": "string", "required": True, "max": 120},
             "text": {"type": "string", "max": 600}, "when": {"type": "string", "max": 40},
             "alarm": {"type": "boolean"}},
            lambda values: ("내 휴대폰", f"알림 보내기: {values['title']}"), notify_owner,
        ))
    ticker = asyncio.create_task(notifier.run())
    if goal_manager is None and "options_factory" not in session_kwargs:
        # Goal agents run on the same backends as the conversation (read per goal), in the same order.
        goal_manager = GoalManager(STATE_DIR, client_factory, on_goal, model=MODEL, max_parallel=MAX_GOALS,
                                   brain=lambda: profile.goal_agent_brain(MODEL) if profile else
                                   {"model": MODEL, "effort": None, "fallback": None},
                                   backends=backends_from_env)
    if os.getenv("ANTHROPIC_BASE_URL") and not backends_from_env():
        # With backends, each CLI gets its own ANTHROPIC_BASE_URL; without them this one reaches every CLI.
        logger.warning("ANTHROPIC_BASE_URL is set in the secretary's environment and no model backend is configured: "
                       "conversations and goal agents will use it")
    reaper = asyncio.create_task(reap_idle())
    yield
    reaper.cancel()
    ticker.cancel()
    for session in list(sessions.values()):
        await session.close()
    sessions.clear()


app = FastAPI(title="Baryon AX voice secretary", docs_url=None, redoc_url=None, openapi_url=None, lifespan=lifespan)


def public_error(status: int) -> dict[str, str]:
    """Stable caller-safe errors. Keep upstream exception text out of the phone."""
    if status in {401, 403}:
        return contract_error("forbidden", "요청 권한이 없어요.", "로그인과 접근 권한을 확인해 주세요.")
    if status == 409:
        return contract_error("approval_required", "사용자 승인이 필요해요.", "화면의 승인 요청을 확인해 주세요.")
    if status in {400, 404, 422}:
        return contract_error("invalid_input", "요청을 처리할 수 없어요.", "입력을 확인한 뒤 다시 시도해 주세요.")
    return contract_error("unavailable", "슬라임을 지금 사용할 수 없어요.", "잠시 후 다시 시도해 주세요.")


@app.exception_handler(HTTPException)
async def secretary_http_error(_: Request, exc: HTTPException) -> JSONResponse:
    return JSONResponse({"error": public_error(exc.status_code)}, status_code=exc.status_code)


@app.exception_handler(RequestValidationError)
async def secretary_validation_error(_: Request, __: RequestValidationError) -> JSONResponse:
    return JSONResponse({"error": public_error(422)}, status_code=422)


def require_key(authorization: str | None) -> None:
    token = (authorization or "").removeprefix("Bearer ").strip()
    if not API_KEY or not hmac.compare_digest(token.encode(), API_KEY.encode()):
        raise HTTPException(401, "invalid secretary key")


app.include_router(make_router(require_key, lambda: execution_broker))


def get_session(session_id: str) -> Session:
    session = sessions.get(session_id)
    if not session or session.closed:
        raise HTTPException(404, "unknown or closed session")
    return session


class StartBody(BaseModel):
    owner: str = Field(min_length=1, max_length=200)


class ProfileBody(BaseModel):
    about: str | None = Field(None, max_length=2000)
    usage: str | None = Field(None, max_length=2000)
    mcp: list[str] | None = Field(None, max_length=50)
    brain: str | None = Field(None, max_length=20)
    goal_brain: str | None = Field(None, max_length=20)


class MemoryBody(BaseModel):
    text: str = Field(min_length=1, max_length=300)


class NotifyBody(BaseModel):
    title: str = Field(min_length=1, max_length=120)
    text: str = Field("", max_length=600)
    when: str | None = Field(None, max_length=40)
    alarm: bool = False


class ImageBody(BaseModel):
    media_type: str = Field(pattern=r"^image/(jpeg|png|webp|gif)$")
    data: str = Field(min_length=16, max_length=7_000_000)  # base64, about 5 MB of image


class TurnBody(BaseModel):
    # Long enough for a transcribed recording (about 40 minutes of speech).
    text: str = Field(min_length=1, max_length=40000)
    images: list[ImageBody] = Field(default_factory=list, max_length=4)
    # Who produced the text, for the log: the voice app (app), a person's Slack message (person), a confirmation
    # button the Slack bridge turned into "응"/"아니" (button), or another bot's post (bot).
    source: str = Field("app", pattern=r"^(app|person|button|bot)$")
    confirm_id: str = Field("", max_length=32)  # the confirmation a button answers


@app.get("/health")
async def health() -> dict:
    active = goal_manager.list(active_only=True) if goal_manager else []
    return {"ok": True, "sessions": len(sessions), "model": MODEL, "brain": BRAIN_MODE, "mcp": MCP_NAMES,
            "configured": bool(API_KEY),
            "goals_running": len(active)}


@app.get("/v1/status")
async def read_status(authorization: str | None = Header(None)) -> dict:
    """Whether the brain can answer: each model backend up or down with its connect time, the one a new call
    starts on, and the last turn's outcome. Names and numbers only; no URL, host or key (status.py)."""
    require_key(authorization)
    if BRAIN_MODE == "tiers":  # ChatGPT -> B300 -> 4090 -> OpenRouter (llm_tiers.py); probed the same way
        probed = [Backend(tier.name, tier.url, tier.model) for tier in tiers_from_env()]
    else:
        probed = backends_from_env()
    return await brain_status.report(probed, MODEL)


@app.get("/v1/board")
async def board(authorization: str | None = Header(None)) -> dict:
    """The app's home: numbered goals (in progress first), reminders waiting to ring, and what needs the owner."""
    require_key(authorization)
    goals = sorted(goal_manager.goals.values(), key=lambda goal: goal.created, reverse=True) if goal_manager else []
    active = ("queued", "running", "needs_input")
    return {
        "in_progress": [goal.brief() for goal in goals if goal.status in active],
        "closed": [goal.brief() for goal in goals if goal.status not in active][:30],
        "reminders": [dict(public(item), status=item["status"]) for item in notifier.pending()] if notifier else [],
        "waiting": [goal.brief() for goal in goals if goal.status == "needs_input"],
        "approvals": execution_broker.pending(),
    }


@app.get("/v1/goals/{goal_id}")
async def goal_detail(goal_id: str, authorization: str | None = Header(None)) -> dict:
    require_key(authorization)
    goal = goal_manager.find(goal_id) if goal_manager else None
    if not goal:
        raise HTTPException(404, "no such goal")
    return goal.detail()


class AnswerBody(BaseModel):
    text: str = Field(min_length=1, max_length=2000)


@app.post("/v1/goals/{goal_id}/answer")
async def goal_answer(goal_id: str, body: AnswerBody, authorization: str | None = Header(None)) -> dict:
    require_key(authorization)
    return {"ok": bool(goal_manager and goal_manager.answer(goal_id, body.text))}


@app.delete("/v1/goals/{goal_id}")
async def goal_cancel(goal_id: str, authorization: str | None = Header(None)) -> dict:
    require_key(authorization)
    return {"ok": bool(goal_manager and goal_manager.cancel(goal_id))}


@app.get("/v1/goals")
async def goals(authorization: str | None = Header(None)) -> dict:
    """Goal agents and their state, for a dashboard or the app (no file paths)."""
    require_key(authorization)
    return {"data": [goal.brief() for goal in goal_manager.list()] if goal_manager else []}


def get_profile() -> Profile:
    if profile is None:
        raise HTTPException(503, "profile not loaded")
    return profile


@app.get("/v1/profile")
async def read_profile(authorization: str | None = Header(None)) -> dict:
    require_key(authorization)
    return get_profile().public()


@app.get("/v1/capabilities")
async def capabilities(authorization: str | None = Header(None)) -> dict:
    """Return schema v1 plus the established phone discovery projection.

    ``version`` and ``items`` remain for clients shipped with the original
    discovery endpoint. New clients should consume the versioned schema
    fields; neither view authorizes execution or exposes configuration.
    """
    require_key(authorization)
    profile_public = get_profile().public()
    schema = capability_schema(
        profile_public,
        goals_available=goal_manager is not None,
        notifications_available=notifier is not None,
    )
    connections = profile_public["mcp"]
    enabled = [item["name"] for item in connections if item["enabled"] and item["installed"]]
    return schema | {
        "version": 1,
        "items": [
            {"id": "conversation", "label": "대화와 정보 찾기", "available": True,
             "execution": "auto", "detail": "읽기 전용 조회는 바로 실행해요."},
            {"id": "mcp", "label": "연결된 업무 도구", "available": bool(enabled),
             "execution": "confirm", "detail": "연결마다 권한이 다르고, 변경 작업은 확인을 받아요.",
             "enabled": enabled},
            {"id": "goals", "label": "백그라운드 목표 에이전트", "available": goal_manager is not None,
             "execution": "confirm", "detail": "작업을 맡기기 전에 확인하고, 작업 공간 밖 접근과 외부 전송을 막아요."},
            {"id": "notifications", "label": "휴대폰 알림", "available": notifier is not None,
             "execution": "auto", "detail": "내 휴대폰 알림과 예약을 관리해요."},
        ],
    }


@app.put("/v1/profile")
async def write_profile(body: ProfileBody, authorization: str | None = Header(None)) -> dict:
    require_key(authorization)
    get_profile().update(about=body.about, usage=body.usage, mcp=body.mcp, brain=body.brain, goal_brain=body.goal_brain)
    return get_profile().public()


@app.post("/v1/memories")
async def add_memory(body: MemoryBody, authorization: str | None = Header(None)) -> dict:
    require_key(authorization)
    try:
        return get_profile().remember(body.text, source="app")
    except ValueError as error:
        raise HTTPException(422, "empty memory") from error


@app.delete("/v1/memories/{memory_id}")
async def delete_memory(memory_id: str, authorization: str | None = Header(None)) -> dict:
    require_key(authorization)
    if not get_profile().forget(memory_id):
        raise HTTPException(404, "no such memory")
    return {"ok": True}


@app.post("/v1/sessions")
async def start(body: StartBody, request: Request, authorization: str | None = Header(None)) -> dict:
    require_key(authorization)
    caller = CallerIdentity.from_headers(request.headers)
    if caller and caller.principal != body.owner:
        raise HTTPException(403, "caller does not own this session")
    if len(sessions) >= MAX_SESSIONS:
        # Free the oldest idle conversation of the same owner before refusing.
        idle = [s for s in sessions.values() if s.owner == body.owner and not s.busy]
        if not idle:
            raise HTTPException(429, "too many conversations")
        oldest = min(idle, key=lambda s: s.last_active)
        sessions.pop(oldest.id, None)
        await oldest.close()
    extra: dict[str, Any] = {"goals": goal_manager} if goal_manager is not None else {}
    if profile is not None:
        extra["profile"] = profile
    if notifier is not None:
        extra["notifier"] = notifier
    mcp_names = profile.mcp_enabled if profile is not None else MCP_NAMES
    brain = profile.conversation_brain(MODEL) if profile is not None else {"model": MODEL}
    if brain.get("effort"):
        extra.update(effort=brain["effort"], fallback=brain["fallback"])
    # B300 -> 4090 -> OpenRouter when configured (backends.py); read per session so tests can set the env.
    if BRAIN_MODE == "claude":  # the tiers mode has its own order (llm_tiers.py) and no Claude CLI
        extra.setdefault("backends", backends_from_env())
    session = Session(client_factory, owner=body.owner, cwd=CWD, model=brain["model"], mcp_names=mcp_names,
                      caller=caller, **extra, **session_kwargs)
    try:
        await session.start()
    except Exception as error:
        logger.exception("cannot start the agent")
        raise HTTPException(503, f"cannot start the agent: {type(error).__name__}") from error
    sessions[session.id] = session
    backend = session.backends[session.backend] if session.backends else None
    return {"id": session.id, "model": backend.model if backend else brain["model"]}


@app.post("/v1/sessions/{session_id}/turn")
async def turn(session_id: str, body: TurnBody, authorization: str | None = Header(None)) -> dict:
    require_key(authorization)
    images = [image.model_dump() for image in body.images]
    used = await get_session(session_id).turn(body.text, images, source=body.source, confirm_id=body.confirm_id)
    logger.info("turn session=%s source=%s used=%s", session_id, body.source, used)
    return {"used": used}


@app.post("/v1/sessions/{session_id}/interrupt")
async def interrupt(session_id: str, authorization: str | None = Header(None)) -> dict:
    require_key(authorization)
    await get_session(session_id).interrupt()
    return {"ok": True}


@app.delete("/v1/sessions/{session_id}")
async def end(session_id: str, authorization: str | None = Header(None)) -> dict:
    require_key(authorization)
    session = sessions.pop(session_id, None)
    if session:
        await session.close()
    return {"ok": True}


@app.get("/v1/sessions/{session_id}/events")
async def events(session_id: str, authorization: str | None = Header(None)) -> StreamingResponse:
    require_key(authorization)
    session = get_session(session_id)

    async def stream():
        yield ": connected\n\n"
        while not session.closed:
            try:
                event = await asyncio.wait_for(session.events.get(), HEARTBEAT_SECONDS)
            except asyncio.TimeoutError:
                yield ": ping\n\n"
                continue
            yield f"data: {json.dumps(event, ensure_ascii=False)}\n\n"

    return StreamingResponse(stream(), media_type="text/event-stream", headers={"Cache-Control": "no-store", "X-Accel-Buffering": "no"})


def get_notifier() -> Notifier:
    if notifier is None:
        raise HTTPException(503, "notifier not loaded")
    return notifier


@app.get("/v1/notifications")
async def list_notifications(authorization: str | None = Header(None)) -> dict:
    require_key(authorization)
    return {"data": [dict(public(item), status=item["status"]) for item in get_notifier().pending()]}


@app.post("/v1/notifications")
async def add_notification(body: NotifyBody, authorization: str | None = Header(None)) -> dict:
    require_key(authorization)
    try:
        item = get_notifier().add(body.title, body.text, body.when, body.alarm, source="api")
    except ValueError as error:
        raise HTTPException(422, str(error)) from error
    return dict(public(item), status=item["status"])


@app.delete("/v1/notifications/{notification_id}")
async def cancel_notification(notification_id: str, authorization: str | None = Header(None)) -> dict:
    require_key(authorization)
    if not get_notifier().cancel(notification_id):
        raise HTTPException(404, "no such notification")
    return {"ok": True}


@app.post("/v1/notifications/{notification_id}/ack")
async def ack_notification(notification_id: str, authorization: str | None = Header(None)) -> dict:
    require_key(authorization)
    return {"ok": get_notifier().ack(notification_id)}


@app.get("/v1/notifications/stream")
async def notification_stream(authorization: str | None = Header(None)) -> StreamingResponse:
    require_key(authorization)
    source = get_notifier()
    queue = source.listen()

    async def stream():
        try:
            yield ": connected\n\n"
            while True:
                try:
                    event = await asyncio.wait_for(queue.get(), HEARTBEAT_SECONDS)
                except asyncio.TimeoutError:
                    yield ": ping\n\n"
                    continue
                yield f"data: {json.dumps(event, ensure_ascii=False)}\n\n"
        finally:
            source.unlisten(queue)

    return StreamingResponse(stream(), media_type="text/event-stream", headers={"Cache-Control": "no-store", "X-Accel-Buffering": "no"})
