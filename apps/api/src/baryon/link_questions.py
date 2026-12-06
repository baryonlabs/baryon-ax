"""Pick one human question that links a Slack thread to organisation knowledge.

This deliberately has no Slack dependency: callers can inspect the proposal first and
the existing router is the only component allowed to deliver it.
"""
from __future__ import annotations

from typing import Any

from .thread_understanding import HUMAN, USER_TOKEN_APP, words


def _thread_key(reading: dict) -> str:
    return f"{reading.get('channel', '')}:{reading.get('thread_ts', '')}"


def _answered(reading: dict, subject: str) -> bool:
    """A human decision/claim about the subject means asking it again is noise."""
    wanted = words(subject)
    if not wanted:
        return False
    for item in [*(reading.get("decisions") or []), *(reading.get("claims") or [])]:
        if item.get("author_kind") not in (None, HUMAN, USER_TOKEN_APP):
            continue
        text = " ".join(str(item.get(k) or "") for k in ("statement", "subject", "predicate", "value"))
        if any(marker in text for marker in ("아직 안 정", "미정", "모르", "확인 못")):
            continue
        if wanted <= words(text) or len(wanted & words(text)) >= min(2, len(wanted)):
            return True
    return False


def _person(reading: dict, subject: str) -> dict[str, str] | None:
    """Prefer the human source; fall back to the thread owner, never a bot."""
    for claim in reading.get("claims") or []:
        if claim.get("author_kind") in (HUMAN, USER_TOKEN_APP) and subject and subject in str(claim.get("subject") or ""):
            if claim.get("by_id"):
                return {"id": str(claim["by_id"]), "name": str(claim.get("by") or claim["by_id"])}
    for decision in reading.get("decisions") or []:
        ids = decision.get("decided_by_ids") or []
        if ids:
            names = decision.get("decided_by") or []
            return {"id": str(ids[0]), "name": str(names[0] if names else ids[0])}
    owner_ids = reading.get("owner_ids") or []
    if owner_ids:
        return {"id": str(owner_ids[0]), "name": str(owner_ids[0])}
    return None


def ranked(reading: dict, changes: dict, data: dict) -> list[dict]:
    """Return ranked candidates. Scores are the number of links/claims settled."""
    candidates: list[dict] = []
    def add(kind: str, subject: str, text: str, evidence: list[str], resolves: int, reason: str) -> None:
        if not subject or _answered(reading, subject):
            return
        person = _person(reading, subject)
        if person is None:  # no safe human addressee
            return
        candidates.append({"kind": kind, "subject": subject, "text": text, "evidence_ts": sorted(set(evidence)),
                           "resolves": resolves, "score": resolves, "reason": reason, "asked_to": person})

    for item in changes.get("contested") or []:
        subject = str(item.get("label") or "")
        add("contested", subject, f"{subject}에 대해 서로 다른 설명이 있습니다. 어느 쪽이 맞는지 확인해 주시겠어요?",
            list(item.get("evidence_ts") or []), max(2, len(item.get("interpretations") or [])), "[쟁점]이 기존 주장들을 함께 정리합니다")
    for item in changes.get("refined") or []:
        if item.get("kind") != "needs_verification":
            continue
        subject = str(item.get("label") or item.get("subject") or "")
        add("needs_verification", subject, f"{subject}에 관한 이 설명을 확인해 주시겠어요?",
            list(item.get("evidence_ts") or []), 1, "다른 봇의 검증 필요 주장을 사람에게 확인합니다")
    for item in changes.get("stubs") or []:
        subject = str(item.get("label") or "")
        add("unlinked_entity", subject, f"{subject}가 기존 지식의 어떤 항목과 연결되는지 알려 주시겠어요?",
            [], 1, "새 엔티티가 기존 온톨로지 노드와 아직 연결되지 않았습니다")
    for item in reading.get("open_questions") or []:
        subject = str(item.get("about") or item.get("question") or "")
        if item.get("ask", True):
            add("gap", subject, str(item.get("question") or ""), list(item.get("evidence_ts") or []), 1,
                "스레드가 남긴 공백을 기존 지식과 연결합니다")
    for claim in reading.get("claims") or []:
        # "협의" records an exception but not the criterion that connects it to policy.
        if claim.get("author_kind") in (HUMAN, USER_TOKEN_APP) and "협의" in str(claim.get("value") or ""):
            subject = str(claim.get("subject") or "")
            person = _person(reading, subject)
            if person:
                candidates.append({"kind": "gap", "subject": subject,
                                   "text": f"{subject}의 납기를 '협의'로 적는 기준이나 범위는 어디까지인가요?",
                                   "evidence_ts": list(claim.get("evidence_ts") or []), "resolves": 1, "score": 1,
                                   "reason": "예외 값은 있으나 기존 정책과 연결하는 적용 기준이 없습니다", "asked_to": person})

    # Same person + subject: one bundled confirmation, retaining all reasons.
    bundled: dict[tuple[str, str], dict] = {}
    for item in candidates:
        key = (item["asked_to"]["id"], item["subject"])
        # Labels often differ only by the slot ("환불" / "환불 승인").  They
        # are one confirmation when their substantive subject overlaps.
        related = next((old_key for old_key, old in bundled.items()
                        if old_key[0] == item["asked_to"]["id"] and words(old["subject"]) & words(item["subject"])), None)
        if related is not None:
            key = related
        prior = bundled.get(key)
        if prior is None:
            bundled[key] = item
        else:
            prior["resolves"] += item["resolves"]
            prior["score"] = prior["resolves"]
            prior["reason"] += "; " + item["reason"]
            prior["evidence_ts"] = sorted(set(prior["evidence_ts"] + item["evidence_ts"]))
            if item["text"] not in prior["text"]:
                prior["text"] = prior["text"].rstrip("? ") + " 그리고 " + item["text"]
    return sorted(bundled.values(), key=lambda x: (-x["score"], x["subject"], x["text"]))


def select(reading: dict, changes: dict, data: dict) -> dict:
    """At most one proposal, excluding a thread's already asked/answered/expired ledger entry."""
    key = _thread_key(reading)
    ledger = (data.get("link_question_ledger") or {}).get(key) or {}
    choices = ranked(reading, changes, data)
    if ledger.get("status") in {"asked", "answered", "expired"}:
        return {"thread": key, "question": None, "candidates": choices,
                "reason": f"already_{ledger['status']}", "ledger": ledger}
    chosen = choices[0] if choices else None
    return {"thread": key, "question": chosen, "candidates": choices, "reason": "selected" if chosen else "no_safe_unanswered_link",
            "ledger": ledger}


def record(data: dict, reading: dict, question: dict, status: str) -> dict:
    """One shared ledger for the Slack confirmation-card path and loop API."""
    ledger = data.setdefault("link_question_ledger", {})
    key = _thread_key(reading)
    row = {"status": status, "question": question.get("text", ""), "asked_to": (question.get("asked_to") or {}).get("id", ""),
           "subject": question.get("subject", "")}
    ledger[key] = row
    return row


HOLDS_LOOP = {"asked", "answered"}


def thread_key_of_ref(ref: str) -> str:
    """``slack:C1:1712.33`` (a loop action's ``source_ref``) → the ledger key ``C1:1712.33``; "" for other sources."""
    parts = str(ref or "").split(":")
    return f"{parts[1]}:{parts[2]}" if len(parts) == 3 and parts[0] == "slack" and parts[1] and parts[2] else ""


def held_back(data: dict, action: dict) -> dict | None:
    """The ledger row that keeps a loop question about this action's thread from being asked: the thread already
    has a question out (a confirmation card or a link question) or one that was answered. None when it may be asked."""
    key = thread_key_of_ref((action or {}).get("source_ref", ""))
    row = (data.get("link_question_ledger") or {}).get(key) if key else None
    return row if row and row.get("status") in HOLDS_LOOP else None
