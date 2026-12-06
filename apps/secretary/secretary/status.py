"""What the phone shows as "브레인": whether a model backend can answer, and which one would.

GET /v1/status (server.py) reports, for each configured backend (backends.py: B300, 4090, OpenRouter, in
that order), whether its host accepts a connection and how long that took, which backend a new call would
start on, and how the last answered turn went. Only names, models and numbers: never a URL, host or key.

Probing is a TCP connect per backend (about a millisecond on the tailnet), cached for PROBE_TTL seconds,
so a phone asking every 15-30 seconds costs almost nothing.
"""

from __future__ import annotations

import asyncio
import time
from typing import Any, Awaitable, Callable
from urllib.parse import urlsplit

from .backends import Backend

PROBE_TTL = 10.0
PROBE_TIMEOUT = 1.5
# A failed turn this recent still marks the brain down, even if the backend's port answers again.
RECENT_FAILURE_SECONDS = 600.0

_last_turn: dict[str, Any] | None = None
_probes: dict[str, tuple[float, int | None]] = {}  # backend name -> (checked at, connect ms or None)
_probe_lock = asyncio.Lock()


def record_turn(backend: str, ok: bool, first_response_ms: int | None = None, now: float | None = None) -> None:
    """Called by session.py when a turn ends: answered (ok) or failed on every backend it tried."""
    global _last_turn
    _last_turn = {"backend": backend, "ok": ok, "at": round(now if now is not None else time.time(), 3),
                  "first_response_ms": first_response_ms}


def last_turn() -> dict[str, Any] | None:
    return dict(_last_turn) if _last_turn else None


def reset() -> None:
    """Tests."""
    global _last_turn
    _last_turn = None
    _probes.clear()


async def connect_ms(backend: Backend, timeout: float = PROBE_TIMEOUT) -> int | None:
    """Milliseconds to open a TCP connection to the backend's host, or None when nothing answers."""
    parts = urlsplit(backend.base_url)
    if not parts.hostname:
        return None
    port = parts.port or (443 if parts.scheme == "https" else 80)
    started = time.perf_counter()
    try:
        _, writer = await asyncio.wait_for(asyncio.open_connection(parts.hostname, port), timeout)
    except (OSError, asyncio.TimeoutError):
        return None
    elapsed = int((time.perf_counter() - started) * 1000)
    writer.close()
    try:
        await writer.wait_closed()
    except OSError:
        pass
    return elapsed


Probe = Callable[[Backend], Awaitable["int | None"]]


async def probe_all(backends: list[Backend], probe: Probe | None = None, now: float | None = None,
                    ttl: float = PROBE_TTL) -> dict[str, int | None]:
    """Connect times for every backend, reusing results younger than `ttl`. Probes run in parallel."""
    now = time.time() if now is None else now
    probe = probe or connect_ms
    async with _probe_lock:
        stale = [b for b in backends if b.name not in _probes or now - _probes[b.name][0] >= ttl]
        if stale:
            results = await asyncio.gather(*(probe(b) for b in stale), return_exceptions=True)
            for backend, result in zip(stale, results):
                _probes[backend.name] = (now, result if isinstance(result, int) else None)
        return {b.name: _probes[b.name][1] for b in backends}


def summarize(backends: list[Backend], probes: dict[str, int | None], turn: dict[str, Any] | None,
              default_model: str, now: float) -> dict[str, Any]:
    """The phone-safe report. `state` is ok, down or unknown; `reason` is a code the app turns into Korean."""
    recent_failure = bool(turn and not turn["ok"] and now - turn["at"] < RECENT_FAILURE_SECONDS)
    if not backends:
        # The workstation's own Claude sign-in: nothing cheap to probe, so only the last turn tells.
        state = "down" if recent_failure else "ok" if turn and turn["ok"] else "unknown"
        brain = {"state": state, "reason": "last_turn_failed" if recent_failure else "", "active": "claude",
                 "model": default_model, "latency_ms": None}
        listed = [{"name": "claude", "model": default_model, "state": state, "latency_ms": None}]
        return {"ok": True, "checked_at": round(now, 3), "brain": brain, "backends": listed, "last_turn": turn}
    listed = [{"name": b.name, "model": b.model, "state": "ok" if probes.get(b.name) is not None else "down",
               "latency_ms": probes.get(b.name)} for b in backends]
    active = next((item for item in listed if item["state"] == "ok"), None)
    if active is None:
        brain = {"state": "down", "reason": "all_backends_down", "active": "", "model": "", "latency_ms": None}
    else:
        brain = {"state": "down" if recent_failure else "ok", "reason": "last_turn_failed" if recent_failure else "",
                 "active": active["name"], "model": active["model"], "latency_ms": active["latency_ms"]}
    return {"ok": True, "checked_at": round(now, 3), "brain": brain, "backends": listed, "last_turn": turn}


async def report(backends: list[Backend], default_model: str,
                 probe: Probe | None = None, now: float | None = None) -> dict:
    now = time.time() if now is None else now
    probes = await probe_all(backends, probe, now=now)
    return summarize(backends, probes, last_turn(), default_model, now)
