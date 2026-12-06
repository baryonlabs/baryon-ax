#!/bin/zsh
# Start the ChatGPT-account bridge on the Mac mini (launchd runs this; see ai.baryon.chatgpt-bridge.plist.example).
# Settings come from an env file outside the repository (default ~/.config/baryon/chatgpt-bridge.env, mode 600):
#   export BRIDGE_API_KEY=...        # openssl rand -hex 24; the secretary's SECRETARY_CHATGPT_KEY
#   export BRIDGE_HOST=100.x.y.z     # this machine's tailnet address (tailscale ip -4)
#   export BRIDGE_PORT=8031
#   export BRIDGE_MODEL=...          # optional; Codex's default model otherwise
set -eu
ENV_FILE="${BRIDGE_ENV_FILE:-$HOME/.config/baryon/chatgpt-bridge.env}"
[[ -f "$ENV_FILE" ]] && source "$ENV_FILE"
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
PYTHON="${BRIDGE_PYTHON:-$(command -v python3)}"
exec "$PYTHON" "$(dirname "$0")/chatgpt_bridge.py"
