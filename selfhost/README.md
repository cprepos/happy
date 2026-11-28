# Self-hosted Happy

Run your own Happy server, voice assistant, CLI agent, and iOS/web app — no
cloud dependencies. Everything runs on your LAN.

## What you get

| Component | What it does | Runs on |
|---|---|---|
| **happy-server** + Postgres | API server, WebSocket sync, voice token and usage routes | Any Linux box (Docker) |
| **happy-cli** | Agent daemon (Claude, OpenCode, etc.) | Same Linux box or any machine with Claude Code |
| **Webapp** | Browser client at your server URL | Served by happy-server from `selfhost/webapp/` when present |
| **iOS app** | Native iPhone and iPad client (`packages/happy-ios`) | Built on a Mac with Xcode |
| **Voice pipeline** | LiveKit + voice agent worker, STT → LLM → TTS | Apple Silicon Mac (launchd); token server in Docker |

The server here is the TypeScript one (`packages/happy-server`), built by
`selfhost/Dockerfile.server`; the Rust server (`happy-server-rs`, compose
profile `rs`, see `docs/deployment.md`) is the alternative. Both serve only
upstream's voice routes. `docker-compose.yml` runs the server beside Postgres with local file storage, no Redis
or S3; its image includes FFmpeg and Python for media processing.

## Architecture

```
iPhone / Browser ──wss──► happy-server ◄─── happy-cli (agent sessions)

iPhone (ElevenLabs Swift SDK)
      │ https + wss
      ▼
  elevenlabs-server (token + LiveKit proxy, packages/elevenlabs-server)
      │
      ▼
  LiveKit room (Mac, launchd com.happy.livekit)
      │
      ▼
  voice agent (Mac, launchd com.happy.voice-agent-el)
      ──► STT (Nemotron) ──► LLM (any OpenAI-compat) ──► TTS (Kokoro)
```

Apps never connect to LiveKit directly. They connect through elevenlabs-server,
which mints the token, dispatches the voice agent and proxies the LiveKit socket.

## Quick start

### 1. Server + database

```sh
cd selfhost
make env          # generates .env with random secrets (edit PUBLIC_URL)
make up           # starts Postgres + happy-server on 127.0.0.1:3005
make status       # verify
```

Put a reverse proxy (Caddy, nginx) in front of port 3005 with TLS for your
domain. Example with Caddy:
```
happy.yourdomain.com {
    reverse_proxy 127.0.0.1:3005
}
```

### 2. CLI agent

```sh
cd selfhost
make cli-install  # see cli.mk for details
```

Or manually: install `happy-cli` from the monorepo, point it at your server URL,
and register it. It connects over WebSocket and appears as a "machine" in the app.

### 3. Webapp

The server serves a web app at its root URL when `selfhost/webapp/index.html`
exists. The Expo web build that used to fill that directory (`make webapp`) went
with upstream's removal of `packages/happy-app`; a build already in
`selfhost/webapp/` keeps being served, and nothing in this repo replaces it yet.

### 4. Voice

LiveKit, the voice agent worker, STT and TTS run on an Apple Silicon Mac under
launchd; STT and TTS use the Mac's GPU via MLX. You still need an LLM somewhere
(a local model on another machine, or any OpenAI-compatible endpoint).

```sh
# On the Mac:
cd selfhost/mac-voice   # runs in place; .venv, logs and bench output are gitignored
./run.sh setup      # installs uv, Python 3.12, .venv, dependencies
./install-service.sh                 # STT (8090) and TTS (8880) as launchd agents, pf-limited to ALLOW_FROM
./livekit/install-livekit.sh         # LiveKit (7880) as com.happy.livekit
./agent/install-agent-el.sh          # the voice agent as com.happy.voice-agent-el (needs agent-el.env)
```

Models download on first start: Nemotron 0.6B (2.5 GB) + Kokoro-82M (0.34 GB).
Idle memory: ~2.3 GB. Requires macOS 14+ and an M1 or later.

On the server, `make elevenlabs-server` (`elevenlabs.mk`) starts the token server.
It signs LiveKit tokens with `LIVEKIT_API_KEY` / `LIVEKIT_API_SECRET` from `.env`;
the same pair goes in the Mac's `~/.config/livekit/keys.yaml` and the worker's
`agent-el.env`, and in `.env.voice` for the tests. Then:

```sh
make voice-status         # LiveKit, STT, TTS, the worker job and the LLM
make voice-smoke          # end-to-end latency test
make elevenlabs-server-e2e
```

See `mac-voice/README.md` for setup, benchmarks and tuning, and `VOICE_SERVICES.md`
for the full contract (endpoints, protocols, latency numbers).

`compose.voice.yml` (`make voice-up`) still holds CUDA copies of STT and TTS for a
GPU Linux box; they are not on the call path.

#### Kokoro TTS details

Kokoro is a lightweight (82M parameter) text-to-speech model that produces
natural-sounding speech. It runs on both CUDA and Apple Silicon (via MLX).

- **GPU path**: runs as a Docker container via `ghcr.io/remsky/kokoro-fastapi-gpu:v0.9.0`.
  First byte in ~100-165 ms, RTF ~0.013. Needs ~1.5 GB VRAM.
- **Mac path**: runs as a Python server using `mlx-audio`. First byte in ~236-390 ms,
  RTF ~0.12-0.15. Needs ~0.3 GB MLX memory idle, up to 3.5 GB peak.
- **API**: OpenAI-compatible (`POST /v1/audio/speech`), supports PCM, WAV, MP3, FLAC, Opus
  streaming. Works with `livekit-plugins-openai` out of the box.
- **Voices**: `GET /v1/audio/voices` lists available voices. Defaults: `af_heart`, `af_bella`,
  `am_michael`, `bf_emma`, `bm_george`. Voices can be blended: `"af_heart+af_bella"`.
- **Config**: `TTS_VOICE` (default voice), `TTS_SPEED` (rate multiplier), `TTS_PORT`.

#### Nemotron STT details

NVIDIA Nemotron 0.6B is a cache-aware streaming speech-to-text model. It
produces cased, punctuated transcripts with very low latency.

- **GPU path**: Docker container built from `selfhost/stt/`. ~1.6 GB VRAM (bf16).
  Partial lag ~43 ms, final after flush ~95 ms. WER 2.2%.
- **Mac path**: Python server using MLX. ~1.24 GB MLX memory.
  Partial lag ~44-55 ms, final ~100-149 ms. Same WER.
- **API**: WebSocket at `/v1/stream` (raw PCM16 in, JSON partials/finals out),
  plus OpenAI-compatible `POST /v1/audio/transcriptions` for file uploads.
- **Config**: `STT_RIGHT_CONTEXT` (latency/accuracy tradeoff), `STT_DTYPE`, `STT_PORT`.

### 5. iOS app (optional)

The native app is `packages/happy-ios`, built with Xcode on a Mac. For a
personal Apple team, `packages/happy-ios/scripts/selfhost-project.sh` generates
a project with its own bundle id and no push or associated domains (see
`packages/happy-ios/AGENTS.md`). Installing on a device, directly or over the
air, is described in `.agents/skills/happy-ios-ota/SKILL.md`.

## Environment files

| File | Purpose | Template |
|---|---|---|
| `selfhost/.env` | Server secrets, Postgres, public URL, LiveKit keys (elevenlabs-server) | `.env.example` |
| `selfhost/.env.voice` | Voice test and smoke config: LiveKit keys, STT/TTS/LLM URLs; GPU compose settings | `.env.voice.example` |

## Directory structure

```
selfhost/
├── README.md              ← you are here
├── docker-compose.yml     ← happy-server + Postgres
├── compose.voice.yml      ← CUDA STT/TTS (optional, not on the call path)
├── compose.elevenlabs.yml ← elevenlabs-server (voice token server)
├── Makefile               ← make up/down/status/logs + includes below
├── voice.mk               ← make voice-status/voice-smoke/voice-agent-e2e-el/...
├── elevenlabs.mk          ← make elevenlabs-server/elevenlabs-server-e2e/...
├── cli.mk                 ← make cli-install/cli-status/...
├── VOICE_SERVICES.md      ← full voice contract (endpoints, protocols, latencies)
├── .env.example
├── .env.voice.example
├── scripts/               ← voice-smoke.sh, check-no-public-livekit.sh
├── stt/                   ← Nemotron STT Docker build context
├── mac-voice/             ← Kokoro TTS + Nemotron STT, LiveKit and the voice agent on Apple Silicon
│   ├── README.md          ← setup, benchmarks, tuning
│   ├── livekit.yaml       ← LiveKit server config
│   ├── livekit/           ← com.happy.livekit installer
│   ├── agent/             ← com.happy.voice-agent-el installer and wrapper
│   ├── run.sh             ← setup/start/stop/status
│   ├── install-service.sh ← launchd + pf firewall
│   ├── tts_server.py
│   ├── stt_server.py
│   └── requirements.txt
└── voice-test/            ← browser test page (make voice-try)
```

## Multiple machines

Happy supports multiple machines. Each computer running `happy-cli` registers as
a "machine" in the app. When starting a new session, you pick which machine to
use. To add a machine:

1. Install `happy-cli` on the new machine
2. Point it at your happy-server URL
3. Register/authenticate it
4. It appears in the app's machine picker

`cli-service/install-service.sh` keeps the daemon running across reboots: a launchd agent on macOS, a systemd user service on Linux.

Voice runs on a separate Mac (section 4): the Mac runs LiveKit, the voice agent
and STT/TTS, and elevenlabs-server on the main server reaches it over the LAN.
