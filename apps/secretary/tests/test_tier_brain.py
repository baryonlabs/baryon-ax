"""SECRETARY_BRAIN=tiers: the text-only conversation over the model tiers, through the real Session."""

from __future__ import annotations

import asyncio
import importlib

from secretary.llm_tiers import Tier, TierChain, TierHTTPError
from secretary.session import Session
from secretary.tier_brain import tier_client_factory, tier_options


def ok(text: str) -> dict:
    return {"choices": [{"message": {"role": "assistant", "content": text}}]}


class Transport:
    def __init__(self, answers: dict[str, object]) -> None:
        self.answers = answers
        self.bodies: list[tuple[str, dict]] = []

    async def __call__(self, url: str, headers: dict, body: dict, timeout: float) -> dict:
        tier = url.split("//")[1].split(".")[0]
        self.bodies.append((tier, body))
        answer = self.answers[tier]
        if answer == "hang":
            await asyncio.sleep(30)
        if isinstance(answer, Exception):
            raise answer
        return answer  # type: ignore[return-value]


def chain(transport: Transport) -> TierChain:
    return TierChain([Tier("chatgpt", "http://chatgpt.test/v1", "", "k", 5),
                      Tier("b300", "http://b300.test/v1", "qwen", "", 5),
                      Tier("openrouter", "http://openrouter.test/v1", "m", "k", 5)], transport=transport)


def session(transport: Transport) -> Session:
    return Session(tier_client_factory(chain(transport)), owner="owner", cwd=".", model="tiers", mcp_names=[],
                   options_factory=tier_options)


async def drain(s: Session, timeout: float = 3.0) -> list[dict]:
    events = []
    while True:
        event = await asyncio.wait_for(s.events.get(), timeout)
        events.append(event)
        if event["type"] == "done":
            return events


def test_tier_zero_answer_reaches_the_app_as_text_then_done() -> None:
    async def run():
        transport = Transport({"chatgpt": ok("김치찌개 어때요?")})
        s = session(transport)
        await s.start()
        assert await s.turn("저녁 추천해 줘") == "answer"
        events = await drain(s)
        assert [e["type"] for e in events] == ["text", "done"]
        assert events[0]["delta"] == "김치찌개 어때요?" and "first_response_ms" in events[0]
        tier, body = transport.bodies[0]
        assert tier == "chatgpt"
        assert body["messages"][0]["role"] == "system" and "대화 전용 모드" in body["messages"][0]["content"]
        assert body["messages"][-1] == {"role": "user", "content": "저녁 추천해 줘"}
        await s.close()
    asyncio.run(run())


def test_falls_through_in_order_and_keeps_history() -> None:
    async def run():
        transport = Transport({"chatgpt": TierHTTPError("http 502"), "b300": TierHTTPError("unreachable"),
                               "openrouter": ok("오픈라우터가 답했어요.")})
        s = session(transport)
        await s.start()
        await s.turn("첫 질문")
        events = await drain(s)
        assert events[0]["delta"] == "오픈라우터가 답했어요."
        assert [tier for tier, _ in transport.bodies] == ["chatgpt", "b300", "openrouter"]
        await s.turn("두 번째")
        await drain(s)
        last = transport.bodies[-1][1]["messages"]  # tier 0 and B300 are cooling down; history goes along
        assert transport.bodies[-1][0] == "openrouter"
        assert [m["content"] for m in last[1:]] == ["첫 질문", "오픈라우터가 답했어요.", "두 번째"]
        await s.close()
    asyncio.run(run())


def test_all_tiers_down_is_spoken_as_an_error_not_silence() -> None:
    async def run():
        failing = TierHTTPError("http 500")
        s = session(Transport({"chatgpt": failing, "b300": failing, "openrouter": failing}))
        await s.start()
        await s.turn("질문")
        events = await drain(s)
        assert events[0]["type"] == "error" and events[0]["message"]  # spoken, not silence
        assert [e["type"] for e in events] == ["error", "done"]
        await s.close()
    asyncio.run(run())


def test_barge_in_drops_the_old_answer_and_answers_the_new_one() -> None:
    async def run():
        transport = Transport({"chatgpt": "hang", "b300": ok("새 질문 답")})
        s = session(transport)
        await s.start()
        await s.turn("오래 걸리는 질문")
        await asyncio.sleep(0.05)
        transport.answers["chatgpt"] = ok("새 질문 답")
        await s.turn("다른 질문")
        events = []
        while not any(e.get("delta") == "새 질문 답" for e in events):
            events.append(await asyncio.wait_for(s.events.get(), 3))
        assert not any(e["type"] == "error" for e in events)
        await s.close()
    asyncio.run(run())


def test_server_switches_to_tiers_only_when_asked(monkeypatch) -> None:
    from secretary import server

    try:
        monkeypatch.delenv("SECRETARY_BRAIN", raising=False)
        assert importlib.reload(server).BRAIN_MODE == "claude"
        assert server.client_factory is server.default_client_factory

        monkeypatch.setenv("SECRETARY_BRAIN", "tiers")
        monkeypatch.setenv("SECRETARY_CHATGPT_URL", "http://chatgpt.test/v1")
        reloaded = importlib.reload(server)
        assert reloaded.BRAIN_MODE == "tiers"
        assert reloaded.session_kwargs == {"options_factory": tier_options}
        assert reloaded.client_factory is not reloaded.default_client_factory
    finally:
        monkeypatch.delenv("SECRETARY_BRAIN", raising=False)
        importlib.reload(server)
