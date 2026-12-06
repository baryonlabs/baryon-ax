"""Ordered OpenAI-compatible model tiers with fall-through, for text-only answers.

    ⓪ chatgpt     the ChatGPT account on the Mac mini, through bridge/chatgpt_bridge.py
    ① b300        vLLM on the B300
    ② 4090        Ollama on the 4090 box
    ③ openrouter  last resort (paid)

A tier is used only when its URL (and, for OpenRouter, the opt-in and key) is set. A call tries
the tiers in that order; an error, an empty answer or a timeout moves on to the next tier. A
tier that failed is skipped for SECRETARY_TIER_COOLDOWN seconds (default 60), so one dead box
does not add its timeout to every spoken turn.

Environment (all optional):
    SECRETARY_CHATGPT_URL / _MODEL / _KEY / _TIMEOUT   bridge base URL (…/v1), model, bearer, seconds
    SECRETARY_B300_URL    / _MODEL / _KEY / _TIMEOUT
    SECRETARY_4090_URL    / _MODEL / _KEY / _TIMEOUT
    SECRETARY_USE_OPENROUTER=1, OPENROUTER_API_KEY, SECRETARY_OPENROUTER_MODEL / _TIMEOUT
    SECRETARY_TIER_COOLDOWN

This module only answers text; it does not change the Claude Agent SDK conversation path.
Errors are logged by tier name and reason only (never keys, prompts or answers).
"""

from __future__ import annotations

import asyncio
import json
import logging
import os
import time
import urllib.error
import urllib.request
from dataclasses import dataclass, field
from typing import Any, Awaitable, Callable, Mapping

logger = logging.getLogger("secretary")

OPENROUTER_URL = "https://openrouter.ai/api/v1"
TRUE = {"1", "true", "yes", "on"}

# Seconds per tier. ChatGPT runs one `codex exec` per call (process start + login check + model):
# measured 2.3-4.1 s (median 2.9 s) for a short Korean answer, 5.1 s on a cold first run, so 8 s
# covers it with margin before the call falls through; see docs/voice-secretary.md.
DEFAULT_TIMEOUTS = {"chatgpt": 8.0, "b300": 20.0, "4090": 20.0, "openrouter": 30.0}


@dataclass(frozen=True)
class Tier:
    name: str
    url: str
    model: str
    key: str = field(default="", repr=False)
    timeout: float = 20.0

    @property
    def endpoint(self) -> str:
        return self.url.rstrip("/") + "/chat/completions"


@dataclass
class TierAnswer:
    text: str
    tier: str
    model: str
    seconds: float
    skipped: list[tuple[str, str]]  # (tier, reason) for every tier tried or skipped before this one


class AllTiersFailed(RuntimeError):
    def __init__(self, failures: list[tuple[str, str]]) -> None:
        super().__init__("no model tier answered: " + ", ".join(f"{name}={reason}" for name, reason in failures))
        self.failures = failures


def _number(env: Mapping[str, str], name: str, default: float) -> float:
    try:
        return float(env.get(name, "") or default)
    except ValueError:
        return default


def tiers_from_env(env: Mapping[str, str] | None = None) -> list[Tier]:
    env = os.environ if env is None else env
    tiers: list[Tier] = []
    for name, prefix in (("chatgpt", "SECRETARY_CHATGPT"), ("b300", "SECRETARY_B300"), ("4090", "SECRETARY_4090")):
        url = env.get(f"{prefix}_URL", "").strip()
        if url:
            tiers.append(Tier(name, url, env.get(f"{prefix}_MODEL", "").strip(), env.get(f"{prefix}_KEY", ""),
                              _number(env, f"{prefix}_TIMEOUT", DEFAULT_TIMEOUTS[name])))
    key = env.get("OPENROUTER_API_KEY", "")
    if env.get("SECRETARY_USE_OPENROUTER", "").strip().lower() in TRUE and key:
        tiers.append(Tier("openrouter", OPENROUTER_URL, env.get("SECRETARY_OPENROUTER_MODEL", "").strip(), key,
                          _number(env, "SECRETARY_OPENROUTER_TIMEOUT", DEFAULT_TIMEOUTS["openrouter"])))
    return tiers


Transport = Callable[[str, dict, dict, float], Awaitable[dict]]


class TierHTTPError(RuntimeError):
    pass


def _post_blocking(url: str, headers: dict, body: dict, timeout: float) -> dict:
    request = urllib.request.Request(url, data=json.dumps(body).encode(), headers=headers, method="POST")
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            return json.loads(response.read())
    except urllib.error.HTTPError as exc:
        raise TierHTTPError(f"http {exc.code}") from None
    except urllib.error.URLError as exc:
        raise TierHTTPError(f"unreachable ({type(exc.reason).__name__})") from None


async def http_post(url: str, headers: dict, body: dict, timeout: float) -> dict:
    return await asyncio.to_thread(_post_blocking, url, headers, body, timeout)


def answer_text(payload: Any) -> str:
    try:
        content = payload["choices"][0]["message"]["content"]
    except (KeyError, IndexError, TypeError):
        return ""
    if isinstance(content, list):
        content = "".join(str(part.get("text", "")) for part in content if isinstance(part, dict))
    return str(content or "").strip()


class TierChain:
    def __init__(self, tiers: list[Tier], *, transport: Transport = http_post, cooldown: float = 60.0,
                 clock: Callable[[], float] = time.monotonic) -> None:
        self.tiers = list(tiers)
        self.transport = transport
        self.cooldown = cooldown
        self.clock = clock
        self._down_until: dict[str, float] = {}

    @classmethod
    def from_env(cls, env: Mapping[str, str] | None = None, **kwargs: Any) -> "TierChain":
        env = os.environ if env is None else env
        kwargs.setdefault("cooldown", _number(env, "SECRETARY_TIER_COOLDOWN", 60.0))
        return cls(tiers_from_env(env), **kwargs)

    @property
    def order(self) -> list[str]:
        return [tier.name for tier in self.tiers]

    def available(self, tier: Tier) -> bool:
        return self.clock() >= self._down_until.get(tier.name, 0.0)

    async def complete(self, messages: list[dict], *, max_tokens: int | None = None) -> TierAnswer:
        failures: list[tuple[str, str]] = []
        candidates = [tier for tier in self.tiers if self.available(tier)]
        for tier in self.tiers:
            if tier not in candidates:
                failures.append((tier.name, "cooling down"))
        if not candidates:  # everything failed recently: try them all again rather than say nothing
            candidates, failures = list(self.tiers), []
        for tier in candidates:
            started = self.clock()
            text, reason = await self._try(tier, messages, max_tokens)
            if reason:
                failures.append((tier.name, reason))
                self._down_until[tier.name] = self.clock() + self.cooldown
                logger.warning("model tier %s failed (%s); falling through", tier.name, reason)
                continue
            self._down_until.pop(tier.name, None)
            seconds = self.clock() - started
            logger.info("model tier %s answered in %.2fs (skipped: %s)", tier.name, seconds,
                        ",".join(name for name, _ in failures) or "-")
            return TierAnswer(text, tier.name, tier.model, seconds, failures)
        raise AllTiersFailed(failures)

    async def _try(self, tier: Tier, messages: list[dict], max_tokens: int | None) -> tuple[str, str]:
        """(answer, "") on success, ("", reason) on failure."""
        body: dict[str, Any] = {"messages": messages, "stream": False}
        if tier.model:
            body["model"] = tier.model
        if max_tokens:
            body["max_tokens"] = max_tokens
        headers = {"Content-Type": "application/json"}
        if tier.key:
            headers["Authorization"] = f"Bearer {tier.key}"
        try:
            payload = await asyncio.wait_for(self.transport(tier.endpoint, headers, body, tier.timeout), tier.timeout)
        except asyncio.TimeoutError:
            return "", f"timeout after {tier.timeout:g}s"
        except asyncio.CancelledError:
            raise
        except Exception as exc:  # any transport failure falls through; keep only the kind of error
            return "", (str(exc)[:80] if isinstance(exc, TierHTTPError) else type(exc).__name__)
        text = answer_text(payload)
        return (text, "") if text else ("", "empty answer")
