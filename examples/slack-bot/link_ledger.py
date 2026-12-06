"""The S5 link-question ledger, from the Slack side: one record per thread of what was asked there and how it ended.

apps/api ``link_questions`` keeps one ledger row per thread (``asked`` → ``answered`` | ``expired``) in the loop
store. The loop's selector (``POST /v1/loop/threads/link-question`` and the merge dry run) skips a thread whose row
is asked, answered or expired, and ``GET /v1/loop/questions`` holds back a loop question about a thread whose row is
asked or answered. This module is how the secretary's confirmation cards write that row
(``POST /v1/loop/threads/link-question/state``), so a card and the loop never ask the same thread the same thing.

Failures are logged and swallowed: the card itself must not depend on the ledger.
"""

from __future__ import annotations

import logging
from typing import Any

logger = logging.getLogger("baryon.slack.ledger")

ASKED, ANSWERED, EXPIRED = "asked", "answered", "expired"


class LinkLedger:
    def __init__(self, baryon: Any) -> None:
        self.baryon = baryon

    def record(self, channel: str, thread_ts: str, status: str, *, text: str = "", subject: str = "",
               asked_to: str = "") -> bool:
        if status not in (ASKED, ANSWERED, EXPIRED):
            raise ValueError(status)
        body = {"understanding": {"channel": channel, "thread_ts": thread_ts},
                "question": {"text": text[:500], "subject": (subject or text)[:200], "asked_to": {"id": asked_to}},
                "status": status}
        try:
            response = self.baryon.as_bot("POST", "/v1/loop/threads/link-question/state", json=body)
            response.raise_for_status()
        except Exception as error:  # noqa: BLE001 - the ledger is shared bookkeeping, never a reason to drop a card
            logger.warning("link-question ledger %s for %s/%s failed (%s)", status, channel, thread_ts, type(error).__name__)
            return False
        logger.info("link-question ledger %s/%s → %s", channel, thread_ts, status)
        return True
