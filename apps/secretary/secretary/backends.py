"""Model backends the conversation can run on, tried in order: B300, then 4090, then OpenRouter.

The conversation is a Claude Code CLI session (session.py). The CLI speaks the Anthropic Messages
API, so each backend is an Anthropic-compatible endpoint the CLI is pointed at through its own
environment (ANTHROPIC_BASE_URL and friends), set per session in ClaudeAgentOptions.env:

    SECRETARY_B300_URL, SECRETARY_B300_MODEL, SECRETARY_B300_KEY?      first choice (vLLM)
    SECRETARY_4090_URL, SECRETARY_4090_MODEL, SECRETARY_4090_KEY?      second (Ollama)
    SECRETARY_USE_OPENROUTER=1, OPENROUTER_API_KEY,                    last resort
        SECRETARY_OPENROUTER_MODEL (default anthropic/claude-sonnet-4.6),
        SECRETARY_OPENROUTER_URL (default https://openrouter.ai/api)

A URL may be written with or without the trailing /v1 (the CLI adds /v1/messages itself). With
none of these set the list is empty and the CLI uses the workstation's own Claude sign-in and
SECRETARY_MODEL, as before.

Every backend but the last runs with CLAUDE_CODE_MAX_RETRIES=0: a backend that is down or
broken fails in about a second, and the session moves on to the next one, instead of the CLI
retrying for minutes while the caller hears nothing.
"""

from __future__ import annotations

import asyncio
import os
from dataclasses import dataclass
from urllib.parse import urlsplit

OPENROUTER_URL = "https://openrouter.ai/api"
OPENROUTER_MODEL = "anthropic/claude-sonnet-4.6"
LAST_BACKEND_RETRIES = "2"


def normalize_base_url(url: str) -> str:
    """The CLI appends /v1/messages, so an OpenAI-style base ending in /v1 loses that suffix."""
    url = url.strip().rstrip("/")
    return url[: -len("/v1")] if url.endswith("/v1") else url


@dataclass(frozen=True)
class Backend:
    name: str
    base_url: str
    model: str
    token: str = ""

    def env(self, last: bool) -> dict[str, str]:
        """Environment for the CLI process. Overrides anything inherited from the service's own env
        (an ANTHROPIC_BASE_URL exported there, or a stray ANTHROPIC_API_KEY)."""
        env = {
            "ANTHROPIC_BASE_URL": self.base_url,
            "ANTHROPIC_AUTH_TOKEN": self.token or "none",
            "ANTHROPIC_API_KEY": "",  # an API key would take precedence over the token
            "ANTHROPIC_MODEL": self.model,
            # Background calls (session titles, summaries) use the small model: keep them on this backend too.
            "ANTHROPIC_SMALL_FAST_MODEL": self.model,
            "ANTHROPIC_DEFAULT_HAIKU_MODEL": self.model,
            "ANTHROPIC_DEFAULT_SONNET_MODEL": self.model,
            "ANTHROPIC_DEFAULT_OPUS_MODEL": self.model,
            "CLAUDE_CODE_MAX_RETRIES": LAST_BACKEND_RETRIES if last else "0",
        }
        return env

    def public(self) -> str:
        """For logs: name, host and model, never the token."""
        return f"{self.name}({urlsplit(self.base_url).netloc or self.base_url}, {self.model})"


def backends_from_env(environ: dict[str, str] | None = None) -> list[Backend]:
    environ = dict(os.environ if environ is None else environ)
    found: list[Backend] = []
    for name in ("B300", "4090"):
        url, model = environ.get(f"SECRETARY_{name}_URL", "").strip(), environ.get(f"SECRETARY_{name}_MODEL", "").strip()
        if url and model:
            found.append(Backend(name.lower(), normalize_base_url(url), model, environ.get(f"SECRETARY_{name}_KEY", "")))
    key = environ.get("OPENROUTER_API_KEY", "").strip()
    if environ.get("SECRETARY_USE_OPENROUTER", "").strip().lower() in {"1", "true", "yes", "on"} and key:
        found.append(Backend("openrouter", normalize_base_url(environ.get("SECRETARY_OPENROUTER_URL", "") or OPENROUTER_URL),
                             environ.get("SECRETARY_OPENROUTER_MODEL", "").strip() or OPENROUTER_MODEL, key))
    return found


async def reachable(backend: Backend, timeout: float = 1.5) -> bool:
    """Whether anything answers on the backend's host and port. A host that is down would otherwise
    hold the first request until the CLI's own timeout."""
    parts = urlsplit(backend.base_url)
    if not parts.hostname:
        return False
    port = parts.port or (443 if parts.scheme == "https" else 80)
    try:
        _, writer = await asyncio.wait_for(asyncio.open_connection(parts.hostname, port), timeout)
    except (OSError, asyncio.TimeoutError):
        return False
    writer.close()
    try:
        await writer.wait_closed()
    except OSError:
        pass
    return True
