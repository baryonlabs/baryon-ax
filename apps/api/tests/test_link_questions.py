"""S5 link-question selector: one human-facing, non-repeated question at most."""
from __future__ import annotations

from baryon import link_questions


def reading(*claims, **extra):
    return {"channel": "CTEST", "thread_ts": "1700000000.000001", "owner_ids": ["UOWNER"],
            "claims": list(claims), "decisions": [], "open_questions": [], **extra}


def test_answer_already_in_thread_means_no_question() -> None:
    data = {}
    result = link_questions.select(reading({"subject": "견적 유효기간", "value": "30일", "author_kind": "human", "by_id": "U1", "by": "han"}),
                                   {"contested": [{"label": "견적 유효기간", "evidence_ts": ["1"]}], "refined": [], "stubs": []}, data)
    assert result["question"] is None


def test_related_confirmations_are_bundled_to_one_question() -> None:
    result = link_questions.select(reading(), {"contested": [
        {"label": "환불 승인", "evidence_ts": ["1"], "interpretations": [{}, {}]},
        {"label": "환불 승인", "evidence_ts": ["2"], "interpretations": [{}, {}]},
    ], "refined": [], "stubs": []}, {})
    assert result["question"] and len(result["candidates"]) == 1 and result["question"]["resolves"] == 4


def test_bot_claim_question_goes_to_human_owner_not_bot() -> None:
    result = link_questions.select(reading({"subject": "배포 담당", "value": "mina", "author_kind": "other_bot", "by_id": "UBOT", "by": "notes"}),
                                   {"contested": [], "refined": [{"kind": "needs_verification", "label": "배포 담당", "evidence_ts": ["2"]}], "stubs": []}, {})
    assert result["question"]["asked_to"]["id"] == "UOWNER"


def test_ledger_prevents_repeat_after_card_or_loop_answer() -> None:
    source = reading()
    question = {"text": "확인", "subject": "승인", "asked_to": {"id": "UOWNER"}}
    data = {}
    link_questions.record(data, source, question, "answered")
    result = link_questions.select(source, {"contested": [{"label": "승인", "evidence_ts": ["3"]}], "refined": [], "stubs": []}, data)
    assert result["question"] is None and result["reason"] == "already_answered"


def test_thread_key_of_a_loop_action_and_what_holds_it_back() -> None:
    assert link_questions.thread_key_of_ref("slack:CTEST:1700000000.000001") == "CTEST:1700000000.000001"
    assert link_questions.thread_key_of_ref("web:abc") == "" and link_questions.thread_key_of_ref("") == ""
    data: dict = {}
    action = {"source_ref": "slack:CTEST:1700000000.000001"}
    assert link_questions.held_back(data, action) is None
    for status, held in (("asked", True), ("answered", True), ("expired", False)):
        link_questions.record(data, reading(), {"text": "확인", "subject": "승인", "asked_to": {"id": "UOWNER"}}, status)
        assert (link_questions.held_back(data, action) is not None) is held
