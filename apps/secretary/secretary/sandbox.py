"""Fail-closed isolation contract for background goal agents.

This module deliberately does not contain a subprocess fallback.  A policy which
only filters commands is useful defence in depth, but is not a sandbox.  Goals
may start only when an adapter can hand the Agent SDK an OS sandbox contract.
"""

from __future__ import annotations

import os
import shutil
import shlex
from dataclasses import dataclass
from pathlib import Path
from typing import Protocol


PACKAGE_EGRESS = ("pypi.org", "files.pythonhosted.org", "registry.npmjs.org", "pub.dev", "storage.googleapis.com")
DEFAULT_COMMANDS = ("git", "python", "python3", "pytest", "uv", "npm", "npx", "node", "dart", "flutter", "make")


@dataclass(frozen=True)
class ResourceLimits:
    wall_seconds: int = 20 * 60
    memory_bytes: int = 2 * 1024 * 1024 * 1024
    output_bytes: int = 1_000_000


@dataclass(frozen=True)
class SandboxPolicy:
    """The complete boundary an adapter must enforce, not merely document."""

    workspace: Path
    git_metadata: Path
    commands: tuple[str, ...] = DEFAULT_COMMANDS
    egress_domains: tuple[str, ...] = PACKAGE_EGRESS
    limits: ResourceLimits = ResourceLimits()


@dataclass(frozen=True)
class SandboxAvailability:
    available: bool
    reason: str = ""


class SandboxAdapter(Protocol):
    """Adapter for an OS/container sandbox supplied by the agent runtime."""

    def availability(self, policy: SandboxPolicy) -> SandboxAvailability: ...

    def sdk_settings(self, policy: SandboxPolicy) -> dict: ...


class UnavailableSandbox:
    """Safe default: never silently execute a goal on the secretary host."""

    def __init__(self, reason: str = "no supported sandbox runtime configured") -> None:
        self.reason = reason

    def availability(self, policy: SandboxPolicy) -> SandboxAvailability:
        return SandboxAvailability(False, self.reason)

    def sdk_settings(self, policy: SandboxPolicy) -> dict:
        raise RuntimeError(self.reason)


class ClaudeCodeSandbox:
    """Adapter for Claude Code's native OS sandbox.

    The SDK owns the process and therefore must be the component that creates
    the OS boundary.  We only enable it after an operator explicitly selects
    it and attests that this installed runtime enforces resource limits.  This
    avoids treating an SDK dictionary or a command allow-list as isolation.
    """

    def availability(self, policy: SandboxPolicy) -> SandboxAvailability:
        if shutil.which("claude") is None:
            return SandboxAvailability(False, "Claude Code sandbox runtime is not installed")
        if os.getenv("SECRETARY_SANDBOX_NATIVE_LIMITS") != "1":
            return SandboxAvailability(False, "native sandbox resource-limit enforcement is not attested")
        if not policy.workspace.is_absolute() or not policy.git_metadata.is_absolute():
            return SandboxAvailability(False, "sandbox mounts must be absolute paths")
        return SandboxAvailability(True)

    def sdk_settings(self, policy: SandboxPolicy) -> dict:
        # `max_buffer_size` and the GoalManager timeout bound SDK traffic and
        # lifetime; the native runtime is responsible for the memory cgroup /
        # platform equivalent declared above.
        return {
            "enabled": True,
            "autoAllowBashIfSandboxed": False,
            "allowUnsandboxedCommands": False,
            "excludedCommands": [],
            "network": {"allowedDomains": list(policy.egress_domains)},
        }


def configured_adapter() -> SandboxAdapter:
    """Return the only enabled production adapter, otherwise a fail-closed one."""
    backend = os.getenv("SECRETARY_SANDBOX_BACKEND", "").strip().lower()
    if backend == "claude-code":
        return ClaudeCodeSandbox()
    if backend:
        return UnavailableSandbox(f"unsupported sandbox backend: {backend}")
    return UnavailableSandbox()


def command_allowed(command: str, policy: SandboxPolicy) -> bool:
    """Accept one explicitly approved executable, never a shell program."""
    if any(token in command for token in (";", "|", "&", "`", "$", ">", "<", "\n")):
        return False
    try:
        argv = shlex.split(command)
    except ValueError:
        return False
    return bool(argv) and Path(argv[0]).name in policy.commands
