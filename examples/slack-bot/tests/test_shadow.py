"""Shadow mode (shadow.py): the whole pipeline on a thread, nothing posted or written, every decision recorded.

Synthetic channel, user and thread ids and invented text only: the repository is public.
"""

from __future__ import annotations

import json
import logging
import os
import stat
import sys
from pathlib import Path

import httpx
import pytest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

import router as routing  # noqa: E402
import shadow_review  # noqa: E402
from baryon_slack_bot import BaryonClient, Config, Dispatcher, Responder  # noqa: E402
from link_ledger import LinkLedger  # noqa: E402
from secretary_bridge import BridgeConfig, SecretaryBridge  # noqa: E402
from shadow import (  # noqa: E402
    CaptureClient, ShadowConfig, ShadowLog, ShadowPathError, ShadowRecorder, decide,
)

BOT, OWNER, PERSON = "UBOTTEST", "UOWNERTEST", "UPERSONTEST"
CH, THREAD = "CSHADOWTEST", "1700000000.000100"
READING = {
    "method": "rules", "channel": CH, "thread_ts": THREAD,
    "purpose": {"text": "워크숍 장소와 예산을 정한다", "evidence_ts": [THREAD]},
    "decisions": [{"statement": "워크숍 장소는 3층 대회의실", "confirmed": True, "decided_by": ["person"], "evidence_ts": [THREAD]}],
    "open_questions": [{"question": "예산 상한은 얼마인가?", "evidence_ts": ["1700000000.000200"]}],
    "requests": [], "claims": [],
}
MERGE = {
    "channel": CH, "thread_ts": THREAD, "method": "rules", "dry_run": True,
    "added": [{"label": "워크숍 장소", "definition": "3층 대회의실"}], "merged": [], "refined": [], "contested": [],
    "relations": [], "stubs": [], "counts": {"added": 1}, "changes": 1,
    "link_question": {"thread": f"{CH}:{THREAD}", "reason": "selected",
                      "question": {"kind": "gap", "subject": "예산 상한", "text": "예산 상한은 얼마인가요?", "score": 1,
                                   "reason": "스레드가 남긴 공백", "asked_to": {"id": OWNER, "name": "owner"}, "evidence_ts": []},
                      "candidates": [{"kind": "gap", "subject": "예산 상한", "text": "예산 상한은 얼마인가요?", "score": 1,
                                      "reason": "스레드가 남긴 공백", "asked_to": {"id": OWNER}, "evidence_ts": []}],
                      "ledger": {}},
}
REPLIES = [
    {"ts": THREAD, "user": PERSON, "text": "워크숍 장소는 3층 대회의실로 하자"},
    {"ts": "1700000000.000200", "user": OWNER, "text": "예산 상한은 아직 안 정했어요"},
]

WRITE_PATHS = ("/v1/loop/actions", "/v1/loop/threads/link-question/state", "/v1/documents", "/v1/loop/rounds")


class StrictWeb:
    """Reads answer; any write is recorded so the test can prove none reached Slack."""

    def __init__(self, replies: list[dict] | None = None) -> None:
        self.replies = replies if replies is not None else REPLIES
        self.writes: list[tuple[str, dict]] = []

    def conversations_replies(self, **kwargs):
        return {"messages": self.replies}

    def conversations_history(self, **kwargs):
        return {"messages": []}

    def __getattr__(self, name: str):
        if name.startswith("_"):
            raise AttributeError(name)
        return lambda **kwargs: self.writes.append((name, kwargs)) or {"ok": True, "ts": "999.1"}


def api(requests: list[dict]) -> httpx.Client:
    def handler(request: httpx.Request) -> httpx.Response:
        body = json.loads(request.content) if request.content else {}
        requests.append({"method": request.method, "path": request.url.path, **body})
        if request.url.path == "/v1/loop/threads/understand":
            return httpx.Response(200, json=READING)
        if request.url.path == "/v1/loop/threads/merge":
            return httpx.Response(200, json={**MERGE, "dry_run": bool(body.get("dry_run"))})
        if request.url.path == "/v1/chat/completions" and body.get("use_retrieval") is False:
            return httpx.Response(200, json={"id": "t", "choices": [{"message": {"content": "NO_ANSWER_IN_THREAD"}}]})
        if request.url.path == "/v1/chat/completions":
            return httpx.Response(200, json={"id": "trace-1", "choices": [{"message": {"content": "예산 상한은 1인당 2만원입니다."}}],
                                             "citations": [{"document_id": "d1", "title": "워크숍_안내.md", "chunk": 1}]})
        return httpx.Response(200, json={"data": [], "ok": True})
    return httpx.Client(base_url="http://api.test", transport=httpx.MockTransport(handler))


class Untouchable:
    """A loop desk / archive / proactive desk that must not be used in a shadow channel."""

    def __getattr__(self, name: str):
        raise AssertionError(f"{name} used in a shadow channel")


def shadow_dispatcher(tmp_path: Path, requests: list[dict], channels: frozenset[str] = frozenset(), text_chars: int = 1500):
    config = Config(api_url="http://api.test", organization_id="org")
    baryon = BaryonClient(config, http=api(requests))
    responder = Responder(config, baryon, BOT)
    responder.read_threads = True
    shadow_config = ShadowConfig(enabled=True, channels=channels, path=str(tmp_path / "shadow" / "shadow.jsonl"), text_chars=text_chars)
    recorder = ShadowRecorder(shadow_config, ShadowLog.from_config(shadow_config), baryon)
    dispatcher = Dispatcher(responder, background=False, shadow=recorder, loop_desk=Untouchable(), archive=Untouchable(),
                            desk=Untouchable())
    return dispatcher, recorder


def mention(text: str = "예산 상한은 얼마야?", ts: str = "1700000000.000300") -> dict:
    return {"type": "app_mention", "channel": CH, "user": PERSON, "ts": ts, "thread_ts": THREAD, "text": f"<@{BOT}> {text}"}


# --------------------------------------------------------------------------- nothing posted, nothing written


def test_shadow_never_posts_reacts_or_writes(tmp_path) -> None:
    requests: list[dict] = []
    dispatcher, recorder = shadow_dispatcher(tmp_path, requests)
    web = StrictWeb()
    route = dispatcher.on_mention(mention(), web)
    assert route.handler == routing.RESPONDER
    # a plain reply in a thread the bot is not in: still read, still recorded, still silent
    dispatcher.on_message({"type": "message", "channel": CH, "user": OWNER, "ts": "1700000000.000400",
                           "thread_ts": "1700000000.000900", "text": "이건 나중에 정해요"}, web)

    assert web.writes == []  # no post, update, reaction, ephemeral, view or upload reached Slack
    assert not [r for r in requests if r["path"] in WRITE_PATHS]
    merges = [r for r in requests if r["path"] == "/v1/loop/threads/merge"]
    assert merges and all(r["dry_run"] is True for r in merges)  # the ontology is only ever dry-run
    chats = [r for r in requests if r["path"] == "/v1/chat/completions"]
    assert chats and all(r.get("record_gap") is False for r in chats)  # no knowledge gap either
    records = recorder.log.records()
    assert len(records) == 2
    assert records[0]["suppressed_calls"].get("chat_postMessage") and records[0]["suppressed_calls"].get("reactions_add")


@pytest.mark.parametrize("text, handler", [("메일 초안 만들어서 보내 줘", "secretary"), ("문서로 추가해줘", "responder"),
                                           ("질문 있어?", "loop")])
def test_handlers_that_act_outside_slack_are_recorded_not_run(tmp_path, text, handler) -> None:
    requests: list[dict] = []
    dispatcher, recorder = shadow_dispatcher(tmp_path, requests)
    dispatcher.bridge = type("Bridge", (), {"from_owner": lambda self, e: True, "working_in": lambda self, e: False,
                                            "handle": lambda self, *a: pytest.fail("secretary ran in shadow mode")})()
    dispatcher.loop_desk = object()  # loop commands are recognized, but the desk must not be called
    dispatcher.responder.intake = type("Intake", (), {"config": type("IntakeConfig", (), {"enabled": True})()})()
    web = StrictWeb()
    route = dispatcher.on_mention({**mention(text), "user": OWNER}, web)
    assert route.handler == handler and web.writes == []
    record = recorder.log.records()[-1]
    assert any("실행하지 않음" in reason for reason in record["reasons"])
    assert not [r for r in requests if r["path"] in WRITE_PATHS]


def test_other_channels_are_handled_live(tmp_path) -> None:
    requests: list[dict] = []
    dispatcher, recorder = shadow_dispatcher(tmp_path, requests, channels=frozenset({"COTHERTEST"}))
    dispatcher.loop_desk = dispatcher.archive = dispatcher.desk = None
    web = StrictWeb()
    dispatcher.on_mention(mention(), web)
    assert [name for name, _ in web.writes if name == "chat_postMessage"]  # this channel is not in shadow mode
    assert recorder.log.records() == []


# --------------------------------------------------------------------------- what a record holds


def test_a_record_holds_every_decision_field(tmp_path) -> None:
    requests: list[dict] = []
    dispatcher, recorder = shadow_dispatcher(tmp_path, requests)
    dispatcher.on_mention(mention(), StrictWeb())
    record = recorder.log.records()[0]
    for key in ("id", "at", "channel", "thread_ts", "ts", "thread", "user", "text", "decision", "would", "reasons",
                "route", "reading", "changeset", "link_question", "reply_text", "suppressed_calls", "errors"):
        assert key in record, key
    assert record["decision"] == "reply" and record["would"] == {"reply": True, "secretary": False, "link_question": True, "merge": True}
    assert record["route"]["intent"] == routing.DOC_QUESTION and record["route"]["reason"]
    assert record["reasons"][0].startswith("route: doc_question/responder")
    assert any(reason.startswith("ontology dry run: added 1") for reason in record["reasons"])
    assert record["reading"]["purpose"] == "워크숍 장소와 예산을 정한다"
    assert record["reading"]["decisions"][0]["statement"] == "워크숍 장소는 3층 대회의실"
    assert record["changeset"] == {"dry_run": True, "counts": {"added": 1, "merged": 0, "refined": 0, "contested": 0,
                                                              "stubs": 0, "relations": 0}, "added": ["워크숍 장소"]}
    assert record["link_question"]["question"]["text"] == "예산 상한은 얼마인가요?"
    assert record["link_question"]["candidates"][0]["asked_to"] == OWNER
    assert "1인당 2만원" in record["reply_text"]
    assert record["errors"] == []


def test_the_decision_order() -> None:
    def route(handler: str, intent: str = "doc_question"):
        return routing.Route(routing.SILENT if handler == "silent" else intent, handler, "test")

    question, change = {"question": {"text": "q"}}, {"added": [{"label": "x"}]}
    assert decide(route("secretary", "action"), question, change)[0] == "secretary"
    assert decide(route("responder"), question, change)[0] == "reply"
    assert decide(route("silent"), question, change)[0] == "link_question"
    assert decide(route("silent"), {"question": None}, change)[0] == "merge"
    assert decide(route("silent"), None, {"added": []})[0] == "silent"


def test_a_silent_thread_reply_with_a_link_question_is_recorded_as_one(tmp_path) -> None:
    requests: list[dict] = []
    dispatcher, recorder = shadow_dispatcher(tmp_path, requests)
    dispatcher.on_message({"type": "message", "channel": CH, "user": OWNER, "ts": "1700000000.000500",
                           "thread_ts": THREAD, "text": "예산은 다음 주에 정해요"}, StrictWeb())
    record = recorder.log.records()[0]
    assert record["route"]["handler"] == "silent" and record["decision"] == "link_question"
    assert record["reply_text"] == ""


# --------------------------------------------------------------------------- privacy and storage


def test_records_are_owner_only_truncated_and_kept_out_of_logs(tmp_path, caplog) -> None:
    requests: list[dict] = []
    dispatcher, recorder = shadow_dispatcher(tmp_path, requests, text_chars=40)
    secret = "이 문장은 로그에 남으면 안 되는 합성 비밀 문구입니다 " * 5
    with caplog.at_level(logging.DEBUG):
        dispatcher.on_mention(mention(secret), StrictWeb())
    path = recorder.log.path
    assert stat.S_IMODE(os.stat(path).st_mode) == 0o600
    assert stat.S_IMODE(os.stat(path.parent).st_mode) == 0o700
    record = recorder.log.records()[0]
    assert len(record["text"]) <= 40 and record["text"].endswith("…")
    assert "합성 비밀 문구" not in caplog.text


def test_a_path_inside_a_git_work_tree_is_refused(tmp_path) -> None:
    (tmp_path / "repo" / ".git").mkdir(parents=True)
    with pytest.raises(ShadowPathError):
        ShadowLog(tmp_path / "repo" / "local" / "shadow.jsonl")
    with pytest.raises(ShadowPathError):
        ShadowLog(ROOT / "shadow.jsonl")  # this repository


def test_retention_drops_old_records(tmp_path) -> None:
    now = [1_800_000_000.0]
    log = ShadowLog(tmp_path / "s" / "shadow.jsonl", retention_days=7, clock=lambda: now[0])
    log.append({"id": "old", "at": now[0] - 8 * 86400})  # the first append of the day applies retention
    log.append({"id": "new", "at": now[0] - 86400})
    assert [r["id"] for r in log.records()] == ["new"]
    log.append({"id": "old2", "at": now[0] - 30 * 86400})
    assert log.prune() == 1 and [r["id"] for r in log.records()] == ["new"]
    assert stat.S_IMODE(os.stat(log.path).st_mode) == 0o600


def test_shadow_config_from_env(monkeypatch) -> None:
    monkeypatch.delenv("SLACK_SHADOW", raising=False)
    assert not ShadowConfig.from_env().enabled
    monkeypatch.setenv("SLACK_SHADOW", "1")
    config = ShadowConfig.from_env()
    assert config.all_channels and config.covers("CANY") and config.covers("DANY")
    monkeypatch.setenv("SLACK_SHADOW", "CAAA, CBBB")
    config = ShadowConfig.from_env()
    assert config.covers("CAAA") and config.covers("CBBB") and not config.covers("CCCC") and not config.all_channels
    monkeypatch.setenv("SLACK_SHADOW", "off")
    assert not ShadowConfig.from_env().enabled


def test_the_capture_client_passes_reads_and_keeps_writes() -> None:
    web = StrictWeb()
    capture = CaptureClient(web)
    assert capture.conversations_replies(channel=CH, ts=THREAD)["messages"] == REPLIES
    posted = capture.chat_postMessage(channel=CH, thread_ts=THREAD, text="준비 중")
    capture.chat_update(channel=CH, ts=posted["ts"], text="최종 답")
    capture.views_open(trigger_id="x", view={})
    capture.api_call("chat.postMessage", json={"channel": CH})
    assert web.writes == [] and capture.reply_text() == "최종 답"
    assert capture.methods() == {"chat_postMessage": 1, "chat_update": 1, "views_open": 1, "api_call": 1}


# --------------------------------------------------------------------------- review and marks


def test_review_lists_shows_and_marks(tmp_path, capsys) -> None:
    requests: list[dict] = []
    dispatcher, recorder = shadow_dispatcher(tmp_path, requests)
    dispatcher.on_mention(mention(), StrictWeb())
    record_id = recorder.log.records()[0]["id"]
    base = ["--path", str(recorder.log.path)]
    assert shadow_review.main(base + ["list", "--unmarked"]) == 0
    assert record_id in capsys.readouterr().out
    assert shadow_review.main(base + ["mark", record_id[:6], "wrong", "--note", "답하지 말았어야 함", "--expected", "silent"]) == 0
    mark = recorder.log.marks()[record_id]
    assert (mark["verdict"], mark["expected"], mark["decision"], mark["thread"]) == ("wrong", "silent", "reply", f"{CH}:{THREAD}")
    assert stat.S_IMODE(os.stat(recorder.log.marks_path).st_mode) == 0o600
    capsys.readouterr()
    assert shadow_review.main(base + ["list", "--unmarked"]) == 0 and record_id not in capsys.readouterr().out
    assert shadow_review.main(base + ["threads"]) == 0 and f"{CH}:{THREAD}" in capsys.readouterr().out
    assert shadow_review.main(base + ["show", record_id]) == 0 and '"verdict": "wrong"' in capsys.readouterr().out
    assert shadow_review.main(base + ["mark", "nope", "right"]) == 1


# --------------------------------------------------------------------------- the secretary's cards and the S5 ledger


class Secretary:
    """Asks to confirm on the first turn; the answer applies it."""

    def __init__(self) -> None:
        self.turns: list[str] = []
        self.queue: list[dict] = []

    def handler(self, request: httpx.Request) -> httpx.Response:
        if request.url.path == "/v1/sessions":
            return httpx.Response(200, json={"id": "s1"})
        if request.url.path.endswith("/turn"):
            text = json.loads(request.content)["text"]
            self.turns.append(text)
            if len(self.turns) == 1 or text.endswith("다시 만들어 줘"):
                self.queue = [{"type": "text", "delta": "초안을 만들었어요."},
                              {"type": "confirm", "id": "c1", "prompt": "팀에 '워크숍 안내' 메일을 보낼까요?"}]
                return httpx.Response(200, json={"used": "answer"})
            self.queue = [{"type": "confirmed", "id": "c1", "allow": text == "응"}, {"type": "done"}]
            return httpx.Response(200, json={"used": "confirm"})
        if request.url.path.endswith("/events"):
            body = "".join(f"data: {json.dumps(e, ensure_ascii=False)}\n\n" for e in self.queue)
            self.queue = []
            return httpx.Response(200, text=body, headers={"content-type": "text/event-stream"})
        return httpx.Response(404)


class Web:
    def __init__(self) -> None:
        self.calls: list[tuple[str, dict]] = []

    def conversations_replies(self, **kwargs):
        return {"messages": []}

    def chat_postMessage(self, **kwargs):
        self.calls.append(("post", kwargs))
        return {"ts": f"800.{len(self.calls)}"}

    def chat_update(self, **kwargs):
        self.calls.append(("update", kwargs))
        return {"ok": True}


def card_bridge(requests: list[dict]) -> tuple[SecretaryBridge, Secretary]:
    secretary = Secretary()
    work = SecretaryBridge(BridgeConfig(url="http://secretary", key="k", users=frozenset({OWNER})),
                           http=httpx.Client(transport=httpx.MockTransport(secretary.handler)), fetch=lambda item: b"")
    config = Config(api_url="http://api.test", organization_id="org")
    work.ledger = LinkLedger(BaryonClient(config, http=api(requests)))
    return work, secretary


def ledger_calls(requests: list[dict]) -> list[tuple[str, str, str]]:
    return [(r["understanding"]["channel"], r["understanding"]["thread_ts"], r["status"])
            for r in requests if r["path"] == "/v1/loop/threads/link-question/state"]


def test_a_card_is_asked_then_answered_in_the_shared_ledger() -> None:
    requests: list[dict] = []
    work, _ = card_bridge(requests)
    web = Web()
    work.handle({"channel": CH, "ts": THREAD, "user": OWNER, "text": "워크숍 안내 메일 초안 만들어서 보내 줘"}, web)
    assert ledger_calls(requests) == [(CH, THREAD, "asked")]
    asked = [r for r in requests if r["path"].endswith("/state")][0]
    assert asked["question"]["text"] == "팀에 '워크숍 안내' 메일을 보낼까요?" and asked["question"]["asked_to"] == {"id": OWNER}
    confirm_ts = work.threads[(CH, THREAD)].confirm_ts
    work.answer_confirmation({"user": {"id": OWNER}, "channel": {"id": CH},
                              "message": {"ts": confirm_ts, "thread_ts": THREAD}}, web, True)
    assert ledger_calls(requests) == [(CH, THREAD, "asked"), (CH, THREAD, "answered")]


def test_a_card_dropped_for_a_new_request_expires_in_the_ledger() -> None:
    requests: list[dict] = []
    work, _ = card_bridge(requests)
    web = Web()
    work.handle({"channel": CH, "ts": THREAD, "user": OWNER, "text": "워크숍 안내 메일 초안 만들어서 보내 줘"}, web)
    work.handle({"channel": CH, "ts": "1700000000.000600", "thread_ts": THREAD, "user": OWNER, "text": "제목 바꿔서 다시 만들어 줘"}, web)
    assert ledger_calls(requests)[:2] == [(CH, THREAD, "asked"), (CH, THREAD, "expired")]


def test_in_shadow_mode_a_card_is_recorded_not_sent_and_not_put_in_the_ledger(tmp_path) -> None:
    requests: list[dict] = []
    work, _ = card_bridge(requests)
    config = ShadowConfig(enabled=True, path=str(tmp_path / "s" / "shadow.jsonl"))
    work.shadow = ShadowRecorder(config, ShadowLog.from_config(config))
    web = Web()
    work.handle({"channel": CH, "ts": THREAD, "user": OWNER, "text": "워크숍 안내 메일 초안 만들어서 보내 줘"}, web)
    assert not [kwargs for name, kwargs in web.calls if name == "post" and "확인" in str(kwargs.get("text", ""))]
    assert not work.threads[(CH, THREAD)].waiting and ledger_calls(requests) == []
    card = work.shadow.log.records()[-1]
    assert card["kind"] == "card" and card["card"]["prompt"] == "팀에 '워크숍 안내' 메일을 보낼까요?"
