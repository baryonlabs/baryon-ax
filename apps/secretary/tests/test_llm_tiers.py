from __future__ import annotations

import asyncio

import pytest

from secretary.llm_tiers import AllTiersFailed, Tier, TierChain, TierHTTPError, tiers_from_env

ENV = {
    "SECRETARY_CHATGPT_URL": "http://chatgpt.test:8031/v1", "SECRETARY_CHATGPT_MODEL": "gpt-test",
    "SECRETARY_CHATGPT_KEY": "bridge-key",
    "SECRETARY_B300_URL": "http://b300.test:8021/v1", "SECRETARY_B300_MODEL": "baryon-ax-qwen",
    "SECRETARY_4090_URL": "http://gpu4090.test:11434/v1", "SECRETARY_4090_MODEL": "qwen-local",
    "SECRETARY_USE_OPENROUTER": "1", "OPENROUTER_API_KEY": "or-key", "SECRETARY_OPENROUTER_MODEL": "some/model",
}


def ok(text: str) -> dict:
    return {"choices": [{"message": {"role": "assistant", "content": text}}]}


class FakeTransport:
    """Answers per host: a dict payload, an exception to raise, or "hang" to never answer."""

    def __init__(self, behaviour: dict[str, object]) -> None:
        self.behaviour = behaviour
        self.calls: list[tuple[str, dict, dict]] = []

    async def __call__(self, url: str, headers: dict, body: dict, timeout: float) -> dict:
        self.calls.append((url, headers, body))
        for host, result in self.behaviour.items():
            if host in url:
                if result == "hang":
                    await asyncio.sleep(60)
                if isinstance(result, Exception):
                    raise result
                return result  # type: ignore[return-value]
        raise AssertionError(f"unexpected url {url}")

    @property
    def hosts(self) -> list[str]:
        return [url.split("//")[1].split(":")[0].split("/")[0] for url, _, _ in self.calls]


class Clock:
    def __init__(self) -> None:
        self.now = 1000.0

    def __call__(self) -> float:
        return self.now


def run(coro):
    return asyncio.run(coro)


def test_order_is_chatgpt_b300_4090_openrouter() -> None:
    tiers = tiers_from_env(ENV)
    assert [t.name for t in tiers] == ["chatgpt", "b300", "4090", "openrouter"]
    assert tiers[0].model == "gpt-test" and tiers[0].key == "bridge-key"
    assert tiers[-1].url == "https://openrouter.ai/api/v1"


def test_tiers_are_optional_and_openrouter_needs_opt_in_and_key() -> None:
    env = {k: v for k, v in ENV.items() if not k.startswith("SECRETARY_CHATGPT")}
    assert [t.name for t in tiers_from_env(env)] == ["b300", "4090", "openrouter"]
    assert "openrouter" not in [t.name for t in tiers_from_env({**ENV, "SECRETARY_USE_OPENROUTER": "0"})]
    assert "openrouter" not in [t.name for t in tiers_from_env({**ENV, "OPENROUTER_API_KEY": ""})]
    assert tiers_from_env({}) == []


def test_timeouts_have_defaults_and_can_be_set() -> None:
    tiers = {t.name: t for t in tiers_from_env({**ENV, "SECRETARY_CHATGPT_TIMEOUT": "7.5",
                                                "SECRETARY_B300_TIMEOUT": "not a number"})}
    assert tiers["chatgpt"].timeout == 7.5
    assert tiers["b300"].timeout == 20.0  # bad value -> default
    assert tiers["openrouter"].timeout == 30.0


def test_key_is_not_in_repr() -> None:
    assert "bridge-key" not in repr(tiers_from_env(ENV)[0])


def test_tier_zero_answers_first_and_nothing_else_is_called() -> None:
    transport = FakeTransport({"chatgpt.test": ok("안녕하세요")})
    chain = TierChain.from_env(ENV, transport=transport)
    answer = run(chain.complete([{"role": "user", "content": "안녕"}]))
    assert (answer.text, answer.tier, answer.model, answer.skipped) == ("안녕하세요", "chatgpt", "gpt-test", [])
    assert transport.hosts == ["chatgpt.test"]
    url, headers, body = transport.calls[0]
    assert url == "http://chatgpt.test:8031/v1/chat/completions"
    assert headers["Authorization"] == "Bearer bridge-key"
    assert body["model"] == "gpt-test" and body["stream"] is False


def test_falls_through_errors_empty_answers_and_timeouts_to_openrouter() -> None:
    tiers = [Tier(t.name, t.url, t.model, t.key, 0.05) for t in tiers_from_env(ENV)]
    transport = FakeTransport({
        "chatgpt.test": TierHTTPError("http 502"),       # bridge: codex login expired
        "b300.test": "hang",                             # B300 unreachable / slow
        "gpu4090.test": {"choices": [{"message": {"content": "  "}}]},  # OOM answer with no text
        "openrouter.ai": ok("오픈라우터 답"),
    })
    answer = run(TierChain(tiers, transport=transport).complete([{"role": "user", "content": "질문"}]))
    assert answer.tier == "openrouter" and answer.text == "오픈라우터 답"
    assert transport.hosts == ["chatgpt.test", "b300.test", "gpu4090.test", "openrouter.ai"]
    assert [name for name, _ in answer.skipped] == ["chatgpt", "b300", "4090"]
    reasons = dict(answer.skipped)
    assert reasons["chatgpt"] == "http 502"
    assert reasons["b300"].startswith("timeout")
    assert reasons["4090"] == "empty answer"


def test_unexpected_exception_falls_through_without_leaking_its_text() -> None:
    transport = FakeTransport({"chatgpt.test": ValueError("secret detail"), "b300.test": ok("b300 답")})
    answer = run(TierChain.from_env(ENV, transport=transport).complete([{"role": "user", "content": "q"}]))
    assert answer.tier == "b300"
    assert answer.skipped == [("chatgpt", "ValueError")]


def test_all_tiers_failing_raises_with_every_reason() -> None:
    transport = FakeTransport({"chatgpt.test": TierHTTPError("http 401"), "b300.test": TierHTTPError("http 500"),
                               "gpu4090.test": TierHTTPError("http 500"), "openrouter.ai": TierHTTPError("http 429")})
    with pytest.raises(AllTiersFailed) as caught:
        run(TierChain.from_env(ENV, transport=transport).complete([{"role": "user", "content": "q"}]))
    assert [name for name, _ in caught.value.failures] == ["chatgpt", "b300", "4090", "openrouter"]


def test_no_tiers_configured_raises() -> None:
    with pytest.raises(AllTiersFailed):
        run(TierChain([]).complete([{"role": "user", "content": "q"}]))


def test_failed_tier_is_skipped_during_cooldown_then_tried_again() -> None:
    clock = Clock()
    transport = FakeTransport({"chatgpt.test": TierHTTPError("http 502"), "b300.test": ok("b300 답")})
    chain = TierChain.from_env({**ENV, "SECRETARY_TIER_COOLDOWN": "60"}, transport=transport, clock=clock)
    run(chain.complete([{"role": "user", "content": "1"}]))
    assert transport.hosts == ["chatgpt.test", "b300.test"]

    clock.now += 30  # still cooling down: tier 0 is not called, the turn does not pay its delay
    answer = run(chain.complete([{"role": "user", "content": "2"}]))
    assert transport.hosts[2:] == ["b300.test"]
    assert answer.skipped == [("chatgpt", "cooling down")]

    clock.now += 31  # cooldown over: tier 0 first again, and it answers now
    transport.behaviour["chatgpt.test"] = ok("돌아왔어요")
    answer = run(chain.complete([{"role": "user", "content": "3"}]))
    assert answer.tier == "chatgpt" and transport.hosts[3:] == ["chatgpt.test"]


def test_when_every_tier_is_cooling_down_all_are_tried_again() -> None:
    clock = Clock()
    transport = FakeTransport({"chatgpt.test": TierHTTPError("http 502"), "b300.test": TierHTTPError("http 502"),
                               "gpu4090.test": TierHTTPError("http 502"), "openrouter.ai": TierHTTPError("http 502")})
    chain = TierChain.from_env(ENV, transport=transport, clock=clock)
    with pytest.raises(AllTiersFailed):
        run(chain.complete([{"role": "user", "content": "1"}]))
    transport.behaviour["chatgpt.test"] = ok("복구")
    answer = run(chain.complete([{"role": "user", "content": "2"}]))
    assert answer.tier == "chatgpt"
