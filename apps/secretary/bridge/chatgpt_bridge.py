#!/usr/bin/env python3
"""ChatGPT-account bridge: an OpenAI-compatible chat endpoint backed by the logged-in Codex CLI.

Runs on the machine where `codex login` was done with a ChatGPT account (the Mac mini) and lets
the voice secretary use that account as its first model tier (secretary/llm_tiers.py).

    POST /v1/chat/completions   {"messages": [...], "model"?: str, "stream"?: false} -> chat.completion
    GET  /v1/models             the one model this bridge serves
    GET  /health                {"ok": true} (no auth, no Codex call)

Text only: no tools, no images, no streaming. Each request runs one `codex exec` in an empty
temporary directory with a read-only sandbox, no user config, and the agent features (shell,
browser, computer use, plugins, ...) turned off, so the model can only answer in text.

The bridge never reads, copies or logs Codex credentials; `codex` itself uses its own login under
CODEX_HOME (default ~/.codex). Request and answer text are not logged unless BRIDGE_LOG_TEXT=1.

Environment:
    BRIDGE_API_KEY      required bearer secret shared with the secretary (SECRETARY_CHATGPT_KEY there)
    BRIDGE_HOST         address to bind (required; the tailnet address, e.g. `tailscale ip -4`).
                        0.0.0.0 / :: are refused.
    BRIDGE_PORT         default 8031
    BRIDGE_CODEX        codex binary (default: `codex` on PATH, then /opt/homebrew/bin/codex)
    BRIDGE_MODEL        model passed to `codex exec -m` (default: Codex's own default)
    BRIDGE_EFFORT       model_reasoning_effort (default low; voice wants a fast first answer)
    BRIDGE_TIMEOUT      seconds before a codex run is killed (default 60)
    BRIDGE_MAX_PARALLEL concurrent codex runs (default 2); more get 429 so the caller falls through
    BRIDGE_DISABLE      comma-separated Codex features to turn off (default: the agent features below)
    BRIDGE_LOG_TEXT     1 to log prompt/answer sizes *and* text (off by default)

Python 3.9+ standard library only, so it runs on the Mac mini's stock Python.
"""

from __future__ import annotations

import hmac
import json
import logging
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Callable, List, Optional, Tuple

logger = logging.getLogger("chatgpt-bridge")

MAX_BODY = 256 * 1024
DEFAULT_DISABLE = (
    "shell_tool,shell_snapshot,apps,browser_use,browser_use_external,computer_use,in_app_browser,"
    "image_generation,multi_agent,plugins,hooks,goals"
)
INSTRUCTIONS = (
    "You are a text-only language model behind an API. Do not run commands, read files or use tools. "
    "Answer the last user message directly, following the system instructions if any."
)


class BridgeError(Exception):
    def __init__(self, status: int, code: str, message: str) -> None:
        super().__init__(message)
        self.status = status
        self.code = code
        self.message = message


def flatten(messages: list) -> str:
    """OpenAI chat messages -> one prompt for `codex exec` (text parts only)."""
    if not isinstance(messages, list) or not messages:
        raise BridgeError(400, "invalid_request", "messages must be a non-empty list")
    lines = [INSTRUCTIONS, ""]
    for message in messages:
        if not isinstance(message, dict):
            raise BridgeError(400, "invalid_request", "each message must be an object")
        role = str(message.get("role", "user"))
        content = message.get("content", "")
        if isinstance(content, list):
            content = "\n".join(str(part.get("text", "")) for part in content
                                if isinstance(part, dict) and part.get("type") == "text")
        content = str(content or "").strip()
        if content:
            lines.append(f"[{role}]\n{content}\n")
    if len(lines) == 2:
        raise BridgeError(400, "invalid_request", "messages have no text")
    return "\n".join(lines)


def find_codex() -> str:
    configured = os.getenv("BRIDGE_CODEX", "")
    if configured:
        return configured
    return shutil.which("codex") or "/opt/homebrew/bin/codex"


def codex_command(codex: str, workdir: str, last_message: str, model: str, effort: str,
                  disabled: List[str]) -> List[str]:
    command = [codex, "exec", "--skip-git-repo-check", "--ephemeral", "--ignore-user-config", "--ignore-rules",
               "-s", "read-only", "-C", workdir, "--color", "never", "--json", "-o", last_message]
    if model:
        command += ["-m", model]
    if effort:
        command += ["-c", f'model_reasoning_effort="{effort}"']
    for feature in disabled:
        command += ["--disable", feature]
    command.append("-")  # prompt from stdin: never on the command line (ps shows argv)
    return command


def codex_error(stdout: str) -> str:
    """The error Codex reported in its JSONL events, if any (message only, for the log)."""
    for line in stdout.splitlines():
        try:
            event = json.loads(line)
        except ValueError:
            continue
        if event.get("type") == "error":
            return str(event.get("message", "error"))[:200]
        if event.get("type") == "turn.failed":
            return str((event.get("error") or {}).get("message", "turn failed"))[:200]
    return ""


Runner = Callable[[List[str], str, float], Tuple[int, str]]


def run_process(command: List[str], stdin: str, timeout: float) -> Tuple[int, str]:
    process = subprocess.run(command, input=stdin, capture_output=True, text=True, timeout=timeout)
    return process.returncode, process.stdout


class Bridge:
    def __init__(self, *, api_key: str, codex: str, model: str = "", effort: str = "low", timeout: float = 60,
                 max_parallel: int = 2, disabled: Optional[List[str]] = None, runner: Runner = run_process,
                 log_text: bool = False) -> None:
        if not api_key:
            raise ValueError("BRIDGE_API_KEY is required")
        self.api_key = api_key
        self.codex = codex
        self.model = model
        self.effort = effort
        self.timeout = timeout
        self.disabled = list(disabled if disabled is not None else DEFAULT_DISABLE.split(","))
        self.runner = runner
        self.log_text = log_text
        self._slots = threading.BoundedSemaphore(max(1, max_parallel))

    @property
    def model_name(self) -> str:
        return self.model or "chatgpt-codex"

    def authorized(self, header: str) -> bool:
        scheme, _, token = (header or "").partition(" ")
        return scheme.lower() == "bearer" and hmac.compare_digest(token.strip().encode(), self.api_key.encode())

    def complete(self, body: dict) -> dict:
        if body.get("stream"):
            raise BridgeError(400, "unsupported", "stream is not supported")
        prompt = flatten(body.get("messages"))
        if not self._slots.acquire(blocking=False):
            raise BridgeError(429, "busy", "bridge is busy")
        started = time.monotonic()
        try:
            text = self._run(prompt)
        finally:
            self._slots.release()
        elapsed = time.monotonic() - started
        logger.info("completion ok seconds=%.2f prompt_chars=%d answer_chars=%d%s", elapsed, len(prompt), len(text),
                    f" answer={text!r}" if self.log_text else "")
        return {
            "id": "chatcmpl-" + uuid.uuid4().hex,
            "object": "chat.completion",
            "created": int(time.time()),
            "model": self.model_name,
            "choices": [{"index": 0, "message": {"role": "assistant", "content": text}, "finish_reason": "stop"}],
        }

    def _run(self, prompt: str) -> str:
        workdir = tempfile.mkdtemp(prefix="chatgpt-bridge-")
        try:
            last_message = os.path.join(workdir, "answer.txt")
            command = codex_command(self.codex, workdir, last_message, self.model, self.effort, self.disabled)
            try:
                code, stdout = self.runner(command, prompt, self.timeout)
            except subprocess.TimeoutExpired:
                raise BridgeError(504, "timeout", "codex did not answer in time")
            except OSError as exc:
                raise BridgeError(502, "codex_unavailable", f"cannot start codex: {exc.strerror or exc}")
            reason = codex_error(stdout)
            try:
                with open(last_message, encoding="utf-8") as handle:
                    text = handle.read().strip()
            except OSError:
                text = ""
            if code != 0 or reason or not text:
                logger.warning("codex failed exit=%s reason=%s", code, reason or "empty answer")
                raise BridgeError(502, "upstream_error", reason or "codex returned no answer")
            return text
        finally:
            shutil.rmtree(workdir, ignore_errors=True)


def make_handler(bridge: Bridge):
    class Handler(BaseHTTPRequestHandler):
        server_version = "chatgpt-bridge"
        sys_version = ""

        def log_message(self, fmt: str, *args) -> None:  # one line per request, no headers or bodies
            logger.info("%s %s", self.address_string(), fmt % args)

        def _send(self, status: int, payload: dict) -> None:
            data = json.dumps(payload, ensure_ascii=False).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def _error(self, error: BridgeError) -> None:
            self._send(error.status, {"error": {"type": error.code, "message": error.message}})

        def _check_auth(self) -> bool:
            if bridge.authorized(self.headers.get("Authorization", "")):
                return True
            self._error(BridgeError(401, "unauthorized", "missing or wrong bearer key"))
            return False

        def do_GET(self) -> None:
            if self.path == "/health":
                self._send(200, {"ok": True})
            elif self.path == "/v1/models":
                if self._check_auth():
                    self._send(200, {"object": "list", "data": [{"id": bridge.model_name, "object": "model",
                                                                 "owned_by": "chatgpt-account"}]})
            else:
                self._error(BridgeError(404, "not_found", "not found"))

        def do_POST(self) -> None:
            if self.path != "/v1/chat/completions":
                self._error(BridgeError(404, "not_found", "not found"))
                return
            if not self._check_auth():
                return
            try:
                length = int(self.headers.get("Content-Length") or 0)
                if length <= 0 or length > MAX_BODY:
                    raise BridgeError(413 if length > MAX_BODY else 400, "invalid_request", "bad body size")
                try:
                    body = json.loads(self.rfile.read(length))
                except ValueError:
                    raise BridgeError(400, "invalid_request", "body is not JSON")
                if not isinstance(body, dict):
                    raise BridgeError(400, "invalid_request", "body must be an object")
                self._send(200, bridge.complete(body))
            except BridgeError as error:
                self._error(error)
            except Exception:  # never leak internals to the caller
                logger.exception("unexpected error")
                self._error(BridgeError(500, "internal", "internal error"))

    return Handler


def check_host(host: str) -> str:
    if not host:
        raise SystemExit("chatgpt_bridge: set BRIDGE_HOST to the tailnet address (tailscale ip -4).")
    if host in {"0.0.0.0", "::", ""}:
        raise SystemExit(f"chatgpt_bridge: refusing BRIDGE_HOST={host} (all interfaces). Use the tailnet address.")
    return host


def main() -> None:
    logging.basicConfig(level=os.getenv("LOG_LEVEL", "INFO"), format="%(asctime)s %(levelname)s %(name)s %(message)s")
    host = check_host(os.getenv("BRIDGE_HOST", ""))
    port = int(os.getenv("BRIDGE_PORT", "8031"))
    api_key = os.getenv("BRIDGE_API_KEY", "")
    if not api_key:
        raise SystemExit("chatgpt_bridge: set BRIDGE_API_KEY (for example: openssl rand -hex 24).")
    disabled = [f.strip() for f in os.getenv("BRIDGE_DISABLE", DEFAULT_DISABLE).split(",") if f.strip()]
    bridge = Bridge(api_key=api_key, codex=find_codex(), model=os.getenv("BRIDGE_MODEL", ""),
                    effort=os.getenv("BRIDGE_EFFORT", "low"), timeout=float(os.getenv("BRIDGE_TIMEOUT", "60")),
                    max_parallel=int(os.getenv("BRIDGE_MAX_PARALLEL", "2")), disabled=disabled,
                    log_text=os.getenv("BRIDGE_LOG_TEXT", "") == "1")
    server = ThreadingHTTPServer((host, port), make_handler(bridge))
    logger.info("listening on %s:%d model=%s codex=%s", host, port, bridge.model_name, bridge.codex)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    sys.exit(main())
