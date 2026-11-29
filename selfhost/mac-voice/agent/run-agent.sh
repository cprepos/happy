#!/bin/sh
# launchd wrapper for the Happy voice agent worker (packages/happy-voice-agent) on a Mac.
# Reads its settings, secrets included, from ~/.config/happy-voice-agent/agent.env (chmod 600),
# which is kept out of git. Installed as com.happy.voice-agent by install-agent.sh.
# VOICE_AGENT_VENV: the venv to run (default: the agent dir's .venv). make hive-services points
# HAPPY_REPO at a hive snapshot, which has no venv, and this at the one in ~/happy.
set -eu
REPO=${HAPPY_REPO:-$HOME/happy}
AGENT_DIR="$REPO/packages/happy-voice-agent"
ENV_FILE=${VOICE_AGENT_ENV:-$HOME/.config/happy-voice-agent/agent.env}
[ -r "$ENV_FILE" ] || { echo "missing $ENV_FILE" >&2; exit 1; }
set -a
. "$ENV_FILE"
set +a
cd "$AGENT_DIR"
exec "${VOICE_AGENT_VENV:-$AGENT_DIR/.venv}/bin/python" agent.py start
