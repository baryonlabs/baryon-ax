"""Shadow mode: run the whole pipeline on live Slack threads, post nothing, write nothing, record what the bot would do.

Before the bot answers, asks link questions or merges threads into the ontology on its own, its owner should see
what it *would* have done on real threads and say whether that was right. With ``SLACK_SHADOW`` on, every message
the router decides on in a shadow channel goes through the same steps as a live one, against a Slack client that
only reads:

* the **route** (router.py): reply / stay silent / route to the secretary, with its reason;
* the **thread reading** (S3, ``POST /v1/loop/threads/understand``): purpose, decisions, open questions;
* the **ontology change set** (S4, ``POST /v1/loop/threads/merge`` with ``dry_run: true`` — nothing is written);
* the **link question** (S5, returned with the dry run): the chosen question and the ranked candidates;
* the **reply text** the responder would have posted (its posts, updates and reactions are captured, not sent; the
  chat call is made with ``record_gap: false`` so no knowledge gap is written either).

Never in shadow mode: posting, updating, reacting, opening views or cards, uploading files, registering documents
(``문서로 추가``), running the secretary (it acts on the owner's accounts), loop commands (they mark questions as
asked), recording loop actions, archiving the channel, the proactive desk, and any ontology or ledger write.

Storage: one append-only JSONL file on the bot host, outside any git work tree (``SLACK_SHADOW_PATH``, default
``~/.baryon-ax/shadow/shadow.jsonl``), owner-only permissions (0600, directory 0700), Slack text cut to
``SLACK_SHADOW_TEXT_CHARS``, records older than ``SLACK_SHADOW_RETENTION_DAYS`` dropped. The owner's right/wrong
marks go to ``shadow-marks.jsonl`` next to it (shadow_review.py); ``apps/api/eval/thread_eval.py --shadow-marks``
scores the agreement. Log lines carry ids and decisions only, never the text.

Environment:

    SLACK_SHADOW=1                    all channels (and DMs); or a comma list of channel ids: C0AAA,C0BBB
    SLACK_SHADOW_PATH=~/.baryon-ax/shadow/shadow.jsonl
    SLACK_SHADOW_MARKS_PATH=          default: shadow-marks.jsonl next to SLACK_SHADOW_PATH
    SLACK_SHADOW_RETENTION_DAYS=14
    SLACK_SHADOW_TEXT_CHARS=1500
"""

from __future__ import annotations

import contextlib
import dataclasses
import json
import logging
import os
import threading
import time
import uuid
from dataclasses import dataclass
from pathlib import Path
from typing import Any

logger = logging.getLogger("baryon.slack.shadow")

REPLY, SILENT, SECRETARY, LINK_QUESTION, MERGE = "reply", "silent", "secretary", "link_question", "merge"
DECISIONS = (REPLY, SILENT, SECRETARY, LINK_QUESTION, MERGE)
VERDICTS = ("right", "wrong")
DEFAULT_PATH = "~/.baryon-ax/shadow/shadow.jsonl"

# Slack Web API methods that only read. Every other method is captured and answered with a fake success.
READ_METHODS = frozenset({
    "auth_test", "bots_info", "conversations_history", "conversations_info", "conversations_members",
    "conversations_replies", "files_info", "team_info", "users_info", "users_list", "users_profile_get",
})
# Handlers that are not run in shadow mode: they act outside Slack or write state.
NOT_RUN = {
    "secretary": "비서는 주인의 계정으로 일하므로 그림자 모드에서는 실행하지 않음",
    "loop": "loop 명령은 질문을 '물어봄'으로 기록하므로 실행하지 않음",
    "doc_intake": "문서 등록은 쓰기이므로 실행하지 않음",
}


class ShadowPathError(ValueError):
    """The shadow file would land inside a git work tree (the repository is public)."""


def _flag(value: str) -> bool:
    return value.strip().lower() in {"1", "true", "yes", "on", "all", "*"}


def inside_git_tree(path: Path) -> Path | None:
    """The work tree root that contains ``path``, if any."""
    for parent in [path, *path.parents]:
        if (parent / ".git").exists():
            return parent
    return None


@dataclass(frozen=True)
class ShadowConfig:
    enabled: bool = False
    channels: frozenset[str] = frozenset()   # empty with enabled: every channel
    path: str = DEFAULT_PATH
    marks_path: str = ""
    retention_days: float = 14.0
    text_chars: int = 1500

    @classmethod
    def from_env(cls) -> ShadowConfig:
        raw = os.getenv("SLACK_SHADOW", "").strip()
        channels: frozenset[str] = frozenset()
        enabled = False
        if raw and raw.lower() not in {"0", "false", "no", "off"}:
            enabled = True
            if not _flag(raw):
                channels = frozenset(part.strip() for part in raw.split(",") if part.strip())
        return cls(enabled=enabled, channels=channels, path=os.getenv("SLACK_SHADOW_PATH", DEFAULT_PATH),
                   marks_path=os.getenv("SLACK_SHADOW_MARKS_PATH", ""),
                   retention_days=float(os.getenv("SLACK_SHADOW_RETENTION_DAYS", "14")),
                   text_chars=int(os.getenv("SLACK_SHADOW_TEXT_CHARS", "1500")))

    @property
    def all_channels(self) -> bool:
        return self.enabled and not self.channels

    def covers(self, channel: str) -> bool:
        return self.enabled and (not self.channels or channel in self.channels)


# --------------------------------------------------------------------------- storage


def _private_file(path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    try:
        os.chmod(path.parent, 0o700)
    except OSError:
        pass
    if not path.exists():
        fd = os.open(path, os.O_CREAT | os.O_WRONLY | os.O_APPEND, 0o600)
        os.close(fd)
    os.chmod(path, 0o600)


@contextlib.contextmanager
def _file_lock(path: Path):
    """An advisory lock next to ``path`` (POSIX); a no-op where fcntl is missing."""
    try:
        import fcntl
    except ImportError:  # pragma: no cover - Windows
        yield
        return
    fd = os.open(str(path) + ".lock", os.O_CREAT | os.O_RDWR, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        fcntl.flock(fd, fcntl.LOCK_UN)
        os.close(fd)


def _read_jsonl(path: Path) -> list[dict]:
    if not path.exists():
        return []
    rows = []
    with path.open(encoding="utf-8") as handle:
        for line in handle:
            line = line.strip()
            if not line:
                continue
            try:
                rows.append(json.loads(line))
            except ValueError:
                logger.warning("skipping an unreadable line in %s", path.name)
    return rows


class ShadowLog:
    """Append-only JSONL of shadow records plus the owner's marks. Retention rewrites the record file once a day,
    keeping only records newer than ``retention_days``; marks keep the decision they judged, not the Slack text."""

    def __init__(self, path: str | Path, marks_path: str | Path = "", retention_days: float = 14.0,
                 allow_repo: bool = False, clock=time.time) -> None:
        self.path = Path(path).expanduser().resolve()
        self.marks_path = Path(marks_path).expanduser().resolve() if marks_path else self.path.with_name("shadow-marks.jsonl")
        if not allow_repo:
            for target in (self.path, self.marks_path):
                root = inside_git_tree(target.parent)
                if root is not None:
                    raise ShadowPathError(f"shadow records hold real Slack text; keep them outside the git work tree {root}")
        self.retention_days = retention_days
        self.clock = clock
        self.lock = threading.Lock()
        self._pruned_at = 0.0

    @classmethod
    def from_config(cls, config: ShadowConfig) -> ShadowLog:
        return cls(config.path, config.marks_path, config.retention_days)

    # ---------------------------------------------------------------- records

    def append(self, record: dict) -> dict:
        with self.lock:
            _private_file(self.path)
            with _file_lock(self.path), self.path.open("a", encoding="utf-8") as handle:
                handle.write(json.dumps(record, ensure_ascii=False, default=str) + "\n")
            if self.clock() - self._pruned_at > 24 * 3600:
                self._prune_locked()
        return record

    def records(self, thread: str = "") -> list[dict]:
        rows = _read_jsonl(self.path)
        return [row for row in rows if not thread or row.get("thread") == thread]

    def get(self, record_id: str) -> dict | None:
        """The record with this id, or the only one whose id starts with it."""
        rows = self.records()
        exact = [row for row in rows if row.get("id") == record_id]
        if exact:
            return exact[-1]
        matches = [row for row in rows if record_id and str(row.get("id", "")).startswith(record_id)]
        return matches[0] if len(matches) == 1 else None

    def prune(self) -> int:
        with self.lock:
            return self._prune_locked()

    def _prune_locked(self) -> int:
        self._pruned_at = self.clock()
        if not self.path.exists() or self.retention_days <= 0:
            return 0
        cutoff = self.clock() - self.retention_days * 86400
        with _file_lock(self.path):  # the bot and shadow_review.py may both prune or append
            return self._rewrite(cutoff)

    def _rewrite(self, cutoff: float) -> int:
        rows = _read_jsonl(self.path)
        kept = [row for row in rows if float(row.get("at") or 0) >= cutoff]
        if len(kept) == len(rows):
            return 0
        tmp = self.path.with_name(self.path.name + ".tmp")
        fd = os.open(tmp, os.O_CREAT | os.O_WRONLY | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            for row in kept:
                handle.write(json.dumps(row, ensure_ascii=False, default=str) + "\n")
        os.replace(tmp, self.path)
        os.chmod(self.path, 0o600)
        dropped = len(rows) - len(kept)
        logger.info("shadow retention: dropped %d record(s) older than %.0f day(s)", dropped, self.retention_days)
        return dropped

    # ---------------------------------------------------------------- marks

    def mark(self, record_id: str, verdict: str, note: str = "", expected: str = "", by: str = "") -> dict:
        """The owner's judgment of one record: right or wrong, with a note and (when wrong) the expected decision."""
        if verdict not in VERDICTS:
            raise ValueError(f"verdict must be one of {VERDICTS}")
        if expected and expected not in DECISIONS:
            raise ValueError(f"expected must be one of {DECISIONS}")
        record = self.get(record_id)
        if record is None:
            raise KeyError(record_id)
        row = {"record_id": record["id"], "verdict": verdict, "note": note[:1000], "expected": expected, "by": by,
               "at": self.clock(), "thread": record.get("thread", ""), "decision": record.get("decision", ""),
               "intent": (record.get("route") or {}).get("intent", ""),
               "link_question": bool((record.get("link_question") or {}).get("question"))}
        with self.lock:
            _private_file(self.marks_path)
            with self.marks_path.open("a", encoding="utf-8") as handle:
                handle.write(json.dumps(row, ensure_ascii=False) + "\n")
        return row

    def marks(self) -> dict[str, dict]:
        """The latest mark per record."""
        latest: dict[str, dict] = {}
        for row in _read_jsonl(self.marks_path):
            latest[str(row.get("record_id", ""))] = row
        return latest


# --------------------------------------------------------------------------- the Slack client that only reads


class CaptureClient:
    """Wraps the Slack Web client: read methods pass through, everything else is captured and never sent."""

    def __init__(self, web: Any) -> None:
        self._web = web
        self.captured: list[tuple[str, dict]] = []

    def __getattr__(self, name: str) -> Any:
        if name.startswith("_"):
            raise AttributeError(name)
        if name in READ_METHODS:
            return getattr(self._web, name)

        def capture(*args: Any, **kwargs: Any) -> dict:
            self.captured.append((name, dict(kwargs)))
            return {"ok": True, "ts": f"shadow.{len(self.captured)}", "channel": kwargs.get("channel", ""),
                    "message": {"ts": f"shadow.{len(self.captured)}"}}

        return capture

    def reply_text(self) -> str:
        """What the bot would have shown: the last text of every message it posted, in order."""
        texts: dict[str, str] = {}
        for index, (name, kwargs) in enumerate(self.captured, start=1):
            if name == "chat_postMessage":
                texts[f"shadow.{index}"] = str(kwargs.get("text") or "")
            elif name == "chat_update" and str(kwargs.get("ts", "")) in texts:
                texts[str(kwargs["ts"])] = str(kwargs.get("text") or "")
        return "\n\n".join(text for text in texts.values() if text)

    def methods(self) -> dict[str, int]:
        counts: dict[str, int] = {}
        for name, _ in self.captured:
            counts[name] = counts.get(name, 0) + 1
        return counts


# --------------------------------------------------------------------------- one record


def clip(text: Any, limit: int) -> str:
    text = str(text or "")
    return text if len(text) <= limit else text[: max(limit - 1, 0)] + "…"


def reading_summary(reading: dict | None, limit: int) -> dict:
    """The S3 reading, short: what the owner needs to judge the decision."""
    if not reading:
        return {}
    small = max(limit // 4, 80)
    return {
        "method": reading.get("method", ""),
        "purpose": clip((reading.get("purpose") or {}).get("text"), small),
        "decisions": [{"statement": clip(d.get("statement"), small), "confirmed": bool(d.get("confirmed")),
                       "evidence_ts": list(d.get("evidence_ts") or [])[:5]} for d in (reading.get("decisions") or [])[:8]],
        "open_questions": [clip(q.get("question") or q.get("text"), small) for q in (reading.get("open_questions") or [])[:6]],
        "requests": len(reading.get("requests") or []),
        "claims": len(reading.get("claims") or []),
        "addressed_to_bot": reading.get("addressed_to_bot"),
    }


CHANGE_KEYS = ("added", "merged", "refined", "contested", "stubs", "relations")


def change_summary(merge: dict | None, limit: int) -> dict:
    """The S4 dry-run change set: counts and the first labels of each kind."""
    if not merge:
        return {}
    small = max(limit // 6, 60)
    out: dict[str, Any] = {"dry_run": bool(merge.get("dry_run", True)), "counts": {}}
    for key in CHANGE_KEYS:
        items = merge.get(key) or []
        if not isinstance(items, list):
            continue
        out["counts"][key] = len(items)
        if items:
            out[key] = [clip(item.get("label") or item.get("subject") or item.get("s") or json.dumps(item, ensure_ascii=False), small)
                        if isinstance(item, dict) else clip(item, small) for item in items[:6]]
    return out


def would_merge(merge: dict | None) -> bool:
    counts = (change_summary(merge, 200) or {}).get("counts") or {}
    return any(counts.get(key) for key in ("added", "merged", "refined", "contested", "relations"))


def question_summary(selector: dict | None, limit: int) -> dict:
    if not selector:
        return {}
    small = max(limit // 4, 80)

    def one(item: dict | None) -> dict | None:
        if not item:
            return None
        return {"kind": item.get("kind", ""), "subject": clip(item.get("subject"), small), "text": clip(item.get("text"), small),
                "score": item.get("score"), "reason": clip(item.get("reason"), small),
                "asked_to": (item.get("asked_to") or {}).get("id", ""), "evidence_ts": list(item.get("evidence_ts") or [])[:5]}

    return {"question": one(selector.get("question")), "reason": selector.get("reason", ""),
            "candidates": [one(item) for item in (selector.get("candidates") or [])[:5]],
            "ledger": (selector.get("ledger") or {}).get("status", "")}


def decide(route, selector: dict | None, merge: dict | None) -> tuple[str, dict[str, bool]]:
    """The one decision the owner judges, and everything the bot would have done."""
    handler = getattr(route, "handler", "silent")
    would = {
        REPLY: not route.silent and handler in ("responder", "loop"),
        SECRETARY: not route.silent and handler == "secretary",
        LINK_QUESTION: bool((selector or {}).get("question")),
        MERGE: would_merge(merge),
    }
    if would[SECRETARY]:
        return SECRETARY, would
    if would[REPLY]:
        return REPLY, would
    if would[LINK_QUESTION]:
        return LINK_QUESTION, would
    if would[MERGE]:
        return MERGE, would
    return SILENT, would


class ShadowRecorder:
    """Records what the bot would have done with one message (Dispatcher.act calls it in shadow channels)."""

    def __init__(self, config: ShadowConfig, log: ShadowLog, baryon: Any = None) -> None:
        self.config, self.log, self.baryon = config, log, baryon

    @classmethod
    def from_env(cls, baryon: Any = None) -> ShadowRecorder | None:
        config = ShadowConfig.from_env()
        if not config.enabled:
            return None
        return cls(config, ShadowLog.from_config(config), baryon)

    def covers(self, channel: str) -> bool:
        return self.config.covers(channel)

    # ---------------------------------------------------------------- the pipeline, read-only

    def _thread_pipeline(self, dispatcher, web, channel: str, thread_ts: str, user: str,
                         errors: list[str]) -> tuple[dict | None, dict | None]:
        from thread_snapshot import ThreadSnapshot, understanding_payload

        responder = dispatcher.responder
        baryon = self.baryon or responder.baryon
        try:
            if dispatcher.snapshots is not None:
                snapshot = dispatcher.snapshots.get(web, channel, thread_ts)
            else:
                snapshot = ThreadSnapshot.fetch(web, channel, thread_ts, responder.directory, responder.bot_user_id)
        except Exception as error:  # noqa: BLE001 - no history scope: no reading
            errors.append(f"thread unreadable: {type(error).__name__}")
            return None, None
        if not len(snapshot):
            return None, None
        payload = understanding_payload(snapshot, me_name=responder.directory.name(responder.bot_user_id, ""))
        reading = baryon.understand(payload, user)
        if not reading:
            errors.append("understanding unavailable")
            return None, None
        try:
            response = baryon.as_bot("POST", "/v1/loop/threads/merge", json={"understanding": reading, "dry_run": True})
            response.raise_for_status()
            merge = response.json()
        except Exception as error:  # noqa: BLE001 - the change set is optional: the rest is still recorded
            errors.append(f"merge dry run failed: {type(error).__name__}")
            merge = None
        if merge is not None and merge.get("dry_run") is not True:
            # The API must echo dry_run; a write would break the shadow promise, so say so loudly.
            logger.error("shadow merge for %s/%s did not come back as a dry run", channel, thread_ts)
            errors.append("merge was not a dry run")
        return reading, merge

    def _reply(self, dispatcher, route, event: dict, capture: CaptureClient, notes: list[str], errors: list[str]) -> None:
        import router as routing

        if route.silent:
            return
        if route.handler in (routing.SECRETARY, routing.LOOP):
            notes.append(NOT_RUN[route.handler])
            return
        if route.intent == routing.DOC_INTAKE:
            notes.append(NOT_RUN["doc_intake"])
            return
        try:
            dispatcher.responder.answer(event, capture, route=dataclasses.replace(route, record_gap=False))
        except Exception as error:  # noqa: BLE001 - a failed answer is recorded, never raised into the event loop
            errors.append(f"reply failed: {type(error).__name__}")

    def record(self, dispatcher, event: dict, web, route) -> dict:
        channel, ts = event.get("channel", ""), event.get("ts", "")
        thread_ts = event.get("thread_ts") or ts
        user = event.get("user", "")
        limit = self.config.text_chars
        capture = CaptureClient(web)
        notes: list[str] = []
        errors: list[str] = []
        self._reply(dispatcher, route, event, capture, notes, errors)
        reading, merge = self._thread_pipeline(dispatcher, capture, channel, thread_ts, user, errors)
        selector = (merge or {}).get("link_question")
        decision, would = decide(route, selector, merge)
        reasons = [f"route: {route.intent}/{route.handler} ({route.method}) — {route.reason}"]
        if selector:
            reasons.append(f"link question: {selector.get('reason', '')}")
        if merge:
            counts = change_summary(merge, limit).get("counts") or {}
            reasons.append("ontology dry run: " + ", ".join(f"{k} {v}" for k, v in counts.items() if v) if any(counts.values())
                           else "ontology dry run: no change")
        reasons += notes
        record = {
            "id": uuid.uuid4().hex[:12], "at": time.time(), "kind": "message",
            "channel": channel, "thread_ts": thread_ts, "ts": ts, "thread": f"{channel}:{thread_ts}", "user": user,
            "text": clip(event.get("text"), limit),
            "decision": decision, "would": would, "reasons": reasons,
            "route": {"intent": route.intent, "handler": route.handler, "method": route.method, "reason": route.reason,
                      "record_gap": route.record_gap},
            "reading": reading_summary(reading, limit),
            "changeset": change_summary(merge, limit),
            "link_question": question_summary(selector, limit),
            "reply_text": clip(capture.reply_text(), limit) if would[REPLY] else "",
            "suppressed_calls": capture.methods(),
            "errors": errors,
        }
        self.log.append(record)
        logger.info("shadow %s %s/%s → %s (%s)", record["id"], channel, ts, decision, route.intent)
        return record

    def card(self, channel: str, thread_ts: str, prompt: str, *, source: str = "secretary") -> dict:
        """A confirmation card the bot would have opened: recorded, not sent, and not put in the ledger."""
        record = {"id": uuid.uuid4().hex[:12], "at": time.time(), "kind": "card", "source": source,
                  "channel": channel, "thread_ts": thread_ts, "ts": "", "thread": f"{channel}:{thread_ts}",
                  "decision": LINK_QUESTION if source == "link_question" else SECRETARY,
                  "would": {"card": True}, "reasons": ["확인 카드: 그림자 모드라 보내지 않음"],
                  "card": {"prompt": clip(prompt, self.config.text_chars)}, "errors": []}
        self.log.append(record)
        logger.info("shadow %s card in %s/%s recorded, not sent", record["id"], channel, thread_ts)
        return record

