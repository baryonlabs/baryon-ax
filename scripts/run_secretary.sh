#!/usr/bin/env bash
# Start the voice secretary (apps/secretary) on this workstation.
#
# It listens on loopback only by default. To let the Slack bot or a phone gateway on another
# machine reach it, bind it to this machine's tailnet address instead (never 0.0.0.0, which
# also opens it to the LAN or a café Wi-Fi):
#
#   SECRETARY_HOST="$(tailscale ip -4)" scripts/run_secretary.sh
#
# Callers then use http://<that tailnet ip>:18603. A container on the same machine can no longer
# use host.docker.internal once the secretary is off loopback; point it at the tailnet address too.
# Configuration (SECRETARY_API_KEY, SECRETARY_MCP, …) comes from the environment; see
# docs/voice-secretary.md. Extra arguments are passed to uvicorn.
set -euo pipefail

HOST="${SECRETARY_HOST:-127.0.0.1}"
PORT="${SECRETARY_PORT:-18603}"

if [[ "$HOST" == "0.0.0.0" || "$HOST" == "::" ]]; then
  echo "run_secretary: refusing SECRETARY_HOST=$HOST (all interfaces). Use 127.0.0.1 or the tailnet address." >&2
  exit 2
fi
if [[ -z "${SECRETARY_API_KEY:-}" ]]; then
  echo "run_secretary: set SECRETARY_API_KEY (for example: openssl rand -hex 24)." >&2
  exit 2
fi

cd "$(dirname "$0")/../apps/secretary"
exec uv run uvicorn secretary.server:app --host "$HOST" --port "$PORT" "$@"
