"""Print how many voice calls are in progress on this Mac's LiveKit server (make hive-services).

A call is a LiveKit room with at least one participant. Reads LIVEKIT_URL, LIVEKIT_API_KEY and
LIVEKIT_API_SECRET from ~/.config/happy-voice-agent/agent.env (or VOICE_AGENT_ENV) and never
prints them. Run with the voice agent's venv (it has livekit-api). Output: one number. Exit 1 on
an error (the message names no secret).
"""

import asyncio
import os
import sys


def read_env(path):
    out = {}
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            k, v = line.split("=", 1)
            out[k.strip().removeprefix("export ").strip()] = v.strip().strip("'\"")
    return out


async def main():
    path = os.environ.get("VOICE_AGENT_ENV") or os.path.expanduser("~/.config/happy-voice-agent/agent.env")
    env = read_env(path)
    url, key, secret = env.get("LIVEKIT_URL"), env.get("LIVEKIT_API_KEY"), env.get("LIVEKIT_API_SECRET")
    if not (url and key and secret):
        raise SystemExit(f"active-calls: {path} lacks LIVEKIT_URL, LIVEKIT_API_KEY or LIVEKIT_API_SECRET")
    url = url.replace("wss://", "https://", 1).replace("ws://", "http://", 1)
    from livekit import api

    lk = api.LiveKitAPI(url, key, secret)
    try:
        rooms = (await lk.room.list_rooms(api.ListRoomsRequest())).rooms
    finally:
        await lk.aclose()
    print(sum(1 for r in rooms if r.num_participants > 0))


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except SystemExit:
        raise
    except Exception as e:  # noqa: BLE001 - one line, no secret in it
        print(f"active-calls: {type(e).__name__}: {str(e)[:200]}", file=sys.stderr)
        sys.exit(1)
