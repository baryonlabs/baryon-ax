"""Opt-in text-only conversation over the ordered model tiers (SECRETARY_BRAIN=tiers).

The default conversation is a Claude Agent SDK session with tools and MCP. With SECRETARY_BRAIN=tiers
the secretary instead answers from llm_tiers.TierChain (ChatGPT account -> B300 -> 4090 ->
OpenRouter): plain conversation only, with no tools, MCP, goal agents, confirmations or screen cards.

TierClient has the small part of ClaudeSDKClient that Session uses (connect, query,
receive_response, interrupt, disconnect) and yields the same message kinds Session._translate reads
(StreamEvent text deltas, then a ResultMessage), so the voice app sees the usual events.

    SECRETARY_TIER_HISTORY   turns of history sent with each request (default 8)
    SECRETARY_TIER_MAX_TOKENS  answer cap per request (default 400; spoken answers are short)
"""

from __future__ import annotations

import asyncio
import logging
import os
from datetime import datetime
from typing import Any, AsyncIterator, Callable
from zoneinfo import ZoneInfo

from .llm_tiers import AllTiersFailed, TierChain

logger = logging.getLogger("secretary")

PERSONA = """너는 사용자의 음성 비서 '슬라임'이다. 사용자는 운전 중이라 화면을 못 볼 수도 있다.
- 말은 결론만 1~2문장의 자연스러운 한국어 구어체로 한다. 마크다운, 표, 코드 블록, URL, 이모지를 쓰지 않는다.
- 숫자와 이름은 듣기 쉽게 말한다. 잘 못 알아들었으면 짐작하지 말고 짧게 되묻는다.
- 지금은 대화 전용 모드다. 메일, 일정, 슬랙, 파일, 원격 작업 같은 도구는 쓸 수 없다. 그런 일을 부탁받으면 지금은 대화만 할 수 있다고 짧게 말한다. 하지 않은 일을 했다고 말하지 않는다.
- 오늘은 {today}이다.{profile}"""

UNAVAILABLE = "지금 답할 수 있는 모델이 없어요. 잠시 뒤에 다시 물어봐 주세요."


class StreamEvent:
    def __init__(self, text: str) -> None:
        self.event = {"type": "content_block_delta", "delta": {"type": "text_delta", "text": text}}


class ResultMessage:
    def __init__(self, tier: str) -> None:
        self.total_cost_usd = None
        self.tier = tier


def tier_options(can_use_tool: Any = None, *, profile: Any = None, **_: Any) -> dict:
    """Session's options_factory in tiers mode: only the system prompt matters (tools are ignored)."""
    today = datetime.now(ZoneInfo(os.getenv("SECRETARY_TZ", "Asia/Seoul"))).strftime("%Y년 %m월 %d일 %A %H시 %M분")
    owner = profile.prompt() if profile is not None else ""
    return {"system": PERSONA.format(today=today, profile=f"\n\n{owner}" if owner else "")}


class TierClient:
    def __init__(self, options: dict, chain: TierChain, *, history_turns: int = 8, max_tokens: int = 400) -> None:
        self.system = str(options.get("system", ""))
        self.chain = chain
        self.history: list[dict] = []
        self.history_turns = history_turns
        self.max_tokens = max_tokens
        self._pending: str | None = None
        self._call: asyncio.Task | None = None
        self._interrupted = False
        self.last_tier = ""  # the tier that gave the last answer, for GET /v1/status (status.py)

    async def connect(self) -> None:
        return None

    async def disconnect(self) -> None:
        await self.interrupt()

    async def interrupt(self) -> None:
        self._interrupted = True
        if self._call is not None and not self._call.done():
            self._call.cancel()

    async def query(self, prompt: Any) -> None:
        if isinstance(prompt, str):
            self._pending = prompt
            return
        texts: list[str] = []  # a stream of SDK user messages (a turn with photos): keep the text only
        async for message in prompt:
            for block in (message.get("message") or {}).get("content") or []:
                if isinstance(block, dict) and block.get("type") == "text":
                    texts.append(str(block.get("text", "")))
        self._pending = "\n".join(texts).strip() + "\n(사진은 이 모드에서 볼 수 없다.)"

    async def receive_response(self) -> AsyncIterator[Any]:
        text, self._pending = self._pending or "", None
        self._interrupted = False
        messages = [{"role": "system", "content": self.system}, *self.history[-2 * self.history_turns:],
                    {"role": "user", "content": text}]
        self._call = asyncio.create_task(self.chain.complete(messages, max_tokens=self.max_tokens))
        try:
            answer = await self._call
        except asyncio.CancelledError:
            if self._interrupted:  # barge-in: the newer request wins, say nothing for this one
                return
            raise
        except AllTiersFailed as failed:
            logger.warning("tiers mode: no tier answered (%s)", ", ".join(f"{n}={r}" for n, r in failed.failures))
            raise RuntimeError(UNAVAILABLE) from None
        finally:
            self._call = None
        self.last_tier = answer.tier
        self.history += [{"role": "user", "content": text}, {"role": "assistant", "content": answer.text}]
        yield StreamEvent(answer.text)
        yield ResultMessage(answer.tier)


def tier_client_factory(chain: TierChain | None = None) -> Callable[[dict], TierClient]:
    """One shared chain (so a tier's cooldown applies to every conversation)."""
    shared = chain or TierChain.from_env()
    history = int(os.getenv("SECRETARY_TIER_HISTORY", "8") or 8)
    max_tokens = int(os.getenv("SECRETARY_TIER_MAX_TOKENS", "400") or 400)
    if not shared.tiers:
        logger.warning("SECRETARY_BRAIN=tiers but no model tier is configured; every turn will fail")
    else:
        logger.info("conversation brain: tiers %s (text only, no tools)", " -> ".join(shared.order))

    def factory(options: dict) -> TierClient:
        return TierClient(options, shared, history_turns=history, max_tokens=max_tokens)

    return factory
