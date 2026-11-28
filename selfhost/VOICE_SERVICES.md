# Voice services contract

This document is for whoever works on the voice agent worker (LiveKit Agents, Python,
`packages/happy-voice-agent/agent_el.py`).

The call path:

```
iOS app (ElevenLabs Swift SDK)
  -> packages/elevenlabs-server (prep-ml, container elevenlabs-server; token + LiveKit proxy)
  -> LiveKit on prep-air (launchd com.happy.livekit, ws://192.168.2.56:7880)
  -> voice agent worker on prep-air (launchd com.happy.voice-agent-el, agent name happy-voice-el)
       STT and TTS on prep-air (launchd com.happy.voice-stt / com.happy.voice-tts, selfhost/mac-voice)
       LLM: coder-voice on prep-ml's LAN gateway (http://192.168.2.72:8904/v1)
```

Everything on the call path except elevenlabs-server runs natively on prep-air (192.168.2.56,
launchd, no Docker); see "prep-air" below and `selfhost/mac-voice/README.md`.

```
make voice-status          # health of prep-air's livekit/stt/tts, the worker job, the LLM, GPU memory
make voice-smoke           # end-to-end check of LiveKit, STT, TTS and the LLM, prints latencies
make voice-agent-e2e-el VOICE_AGENT_E2E_EL_ARGS="--livekit ws://192.168.2.56:7880"
                           # a conversation with the running worker, acting as the Swift SDK
make elevenlabs-server-e2e # the same through elevenlabs-server and Caddy (elevenlabs.mk)
make voice-agent-test      # the worker's unit tests, no services needed
make voice-try             # browser test page on http://127.0.0.1:8897
```

Tests and `voice-smoke` read their config and secrets from `selfhost/.env.voice` (gitignored;
template `.env.voice.example`). The worker on prep-air reads `~/.config/happy-voice-agent/agent-el.env`.

## Service map

| Service | Where | Listens on | Model |
|---|---|---|---|
| LiveKit | prep-air, launchd `com.happy.livekit` | `192.168.2.56:7880` (HTTP + WS signaling), ICE/TCP 7881, UDP 50000-50100 | LiveKit 1.13.x (Homebrew) |
| STT | prep-air, launchd `com.happy.voice-stt` | `:8090` | `nvidia/nemotron-speech-streaming-en-0.6b` (MLX, `selfhost/mac-voice/stt_server.py`) |
| TTS | prep-air, launchd `com.happy.voice-tts` | `:8880` | Kokoro-82M (MLX, `selfhost/mac-voice/tts_server.py`), fine-tuned `am_morgan` |
| Voice agent | prep-air, launchd `com.happy.voice-agent-el` | `127.0.0.1:8792` (health) | `packages/happy-voice-agent/agent_el.py` (LiveKit Agents 1.8.9) |
| LLM | prep-ml host coder stack (systemd, not managed here) | `192.168.2.72:8904` (agentgateway LAN listener, per-Mac key) | `coder-voice`; see the LLM section |
| Token server | prep-ml, container `elevenlabs-server` | `127.0.0.1:3015`, public through Caddy at `/elevenlabs/` | `packages/elevenlabs-server` |

The prep-ml GPU copies of STT and TTS (`selfhost/compose.voice.yml`, Compose project
`happy-voice`, `make voice-up`) and the opt-in local LLM (profile `local-llm`) are not on the call
path. Their API is the same as prep-air's, which is why the STT and TTS sections below still
describe both.

LiveKit has no public endpoint. The app reaches it only through elevenlabs-server's proxy.

## prep-air

| What | Where |
|---|---|
| LiveKit | launchd `com.happy.livekit`, `selfhost/mac-voice/livekit/` (plist template, `install-livekit.sh`), log `selfhost/mac-voice/logs/livekit.log` |
| LiveKit config (no secrets) | `selfhost/mac-voice/livekit.yaml`: signaling 7880, ICE/TCP 7881, UDP 50000-50100, `node_ip` 192.168.2.56, ICE limited to that address, `empty_timeout` 300, `departure_timeout` 20, no participant cap |
| LiveKit keys | `~/.config/livekit/keys.yaml` (chmod 600, `key_file`): one `name: secret` line per consumer |
| Voice agent | launchd `com.happy.voice-agent-el`, `selfhost/mac-voice/agent/` (`run-agent-el.sh`, plist template, `install-agent-el.sh`), env `~/.config/happy-voice-agent/agent-el.env` (chmod 600), log `selfhost/mac-voice/logs/agent-el.log`, health `127.0.0.1:8792` |
| elevenlabs-server | `ELEVENLABS_LIVEKIT_URL` (default `ws://192.168.2.56:7880`) and `LIVEKIT_API_KEY`/`LIVEKIT_API_SECRET` in `selfhost/.env` |

LAN only: no Caddy site, no router forward. The worker reaches STT/TTS on loopback and the LLM on
prep-ml's LAN gateway (`http://192.168.2.72:8904/v1`, prep-air's gateway key, model `coder-voice`).

**Every worker on this LiveKit must set an explicit `agent_name` and be dispatched explicitly.**
A worker with no `agent_name` is auto-dispatched into every new room. The voice agent registers
as `happy-voice-el`; elevenlabs-server dispatches it by that name (`ELEVENLABS_AGENTS`).

`make voice-status` probes prep-air's LiveKit, STT, TTS and the two launchd jobs.
`scripts/check-no-public-livekit.sh` checks the public paths stay closed and the internal ones
(prep-ml host and the server container to 192.168.2.56:7880/7881) work.

## LiveKit

- API key/secret: `LIVEKIT_API_KEY` / `LIVEKIT_API_SECRET`, the same pair in `selfhost/.env`
  (elevenlabs-server), `selfhost/.env.voice` (tests) and the worker's `agent-el.env`.
- Worker URL (same host): `ws://127.0.0.1:7880`. From prep-ml: `ws://192.168.2.56:7880`. No client URL.
- Health: `GET http://192.168.2.56:7880/` -> `OK`.
- Token: a standard LiveKit JWT (`livekit-api` `AccessToken(...).with_grants(VideoGrants(room_join=True, room=...))`).
- Room settings: `empty_timeout: 300`, `departure_timeout: 20` (`selfhost/mac-voice/livekit.yaml`).

## STT: Nemotron streaming (`http://127.0.0.1:8090`)

No LiveKit plugin speaks to Nemotron directly, so this is a small custom server
(`selfhost/stt/server.py`). The worker needs a thin `stt.STT` subclass with `streaming=True`
that relays audio frames to the websocket below.

### `GET /health`
`200 {"status":"ok","model":"nvidia/nemotron-speech-streaming-en-0.6b","sample_rate":16000,"chunk_ms":160,"att_context_size":[70,1],"device":"cuda","dtype":"bf16"}`; `503 {"status":"loading"}` while the model loads.

### `WS /v1/stream?sample_rate=16000[&endpoint_ms=0][&interim_results=true]`
- **In, binary:** raw PCM16 little-endian, mono, 16 kHz, any frame size (20 ms = 640 bytes is typical). Resample LiveKit's 48 kHz frames before sending (`rtc.AudioResampler`).
- **In, text (JSON control):**
  - `{"type":"flush"}` ends the current segment now. The server pads silence, emits a `final`, and starts a new segment on the same socket. Send this when VAD or the turn detector says the user stopped.
  - `{"type":"reset"}` drops the current segment without emitting a final.
  - `{"type":"close"}` (or `eof`) finalises any pending audio, sends `{"type":"closed"}` and closes.
- **Out (JSON text):**
  - `{"type":"ready","model":...,"sample_rate":16000,"chunk_ms":160}` once, on connect.
  - `{"type":"partial","segment_id":0,"text":"Hey tell Claude to","audio_ms":1440}` whenever the hypothesis changes. `text` is the whole segment so far, not a delta.
  - `{"type":"final","segment_id":0,"text":"...","audio_ms":4960,"flush_ms":81.4}` after `flush`, after `close`, or after an endpoint.
  - `{"type":"error","message":"..."}`.
- `endpoint_ms` > 0 turns on a simple server-side endpoint: a `final` is sent after the transcript has not changed for that many ms of audio. Leave it at 0 when the worker has Silero VAD and the turn detector, and use `flush` instead.
- Output is cased and punctuated. Each socket has its own decoder state; GPU steps from all sockets share one lock, and each step takes about 10-20 ms.
- Latency setting: `STT_RIGHT_CONTEXT` (0 = 80 ms chunks, 1 = 160 ms [default], 6 = 560 ms, 13 = 1120 ms).
  A 90-clip benchmark (3 voices, 3 SNRs) found 1/6/13 within noise of each other -- WER 5.39 / 5.23 /
  5.10 %, median 0.00 % at all three, and 6 *worse* than 1 at 10 dB -- so 1 takes the ~400 ms that 6
  adds to every emission.
  The checkpoint ships these four and no others; NeMo's own default is 13. Larger look-ahead is
  billed on *every* emission, not just the last one: the encoder cannot emit a token until that
  many frames have arrived, so 6 adds ~400 ms and 13 ~960 ms before the turn detector even sees
  the transcript.

  Measured here (90 clips, 3 voices, clean/20 dB/10 dB, each streamed in real time through its own
  STT container): WER mean 5.39% at rc=1, 5.23% at rc=6, 5.10% at rc=13 — median 0.00% at all three,
  and the per-SNR split shows the spread is noise (rc=13 ties rc=1 at 20 dB; rc=6 is worse than rc=1
  at 10 dB). What is left at every setting is acoustic substitution, not truncation: "push it to main"
  → "push it to Maine", "stop for a second" → "stop the second". No first- or last-word loss at any
  setting, because `_finish()` in `stt/server.py` pads the tail by one full chunk — which is also why
  NeMo issue #16310 (cache-aware streaming dropping a short final chunk) does not reach us.

  So accuracy is not the reason for the default; 6 is set deliberately, and 1 is the setting to go
  back to if the added latency is felt in conversation.
- Precision: `STT_DTYPE` (`bf16` [default] or `fp32`). bf16 runs the conformer encoder in bfloat16; the
  mel preprocessor and the RNNT decoder + joint stay in fp32. VRAM per process (nvidia-smi): about
  1.6 GB in bf16 against 2.8 GB in fp32 (5.1 GB before the model was loaded on the CPU first and the
  allocator was set to `expandable_segments`), unchanged with two concurrent streams. On 24 Kokoro clips
  (12 coding sentences, 6 voices, 134 s) bf16 and fp32 give word-for-word identical transcripts
  (2.2% WER streaming and file) with the same latency.

### `POST /v1/audio/transcriptions` (OpenAI-style)
multipart `file` (any format libsndfile reads; resampled to 16 kHz), optional `response_format=text`.
-> `{"text":"...","duration":4.717,"processing_s":0.12}`. Uses offline (whole-utterance) decoding.

## TTS: Kokoro-FastAPI (`http://127.0.0.1:8880`)

OpenAI-compatible, so it works with `livekit-plugins-openai`'s `openai.TTS(base_url="http://127.0.0.1:8880/v1", api_key="x", model="kokoro", voice="af_heart")`.

### `POST /v1/audio/speech`
```json
{"model":"kokoro","input":"Hello there.","voice":"af_heart","response_format":"pcm","stream":true,"speed":1.0}
```
- `response_format: "pcm"` returns raw PCM16 LE, mono, **24 kHz**, streamed as chunked transfer. `mp3`, `opus`, `wav` and `flac` also work.
- Voices: `GET /v1/audio/voices` -> `{"voices":[{"id":"af_heart",...},...]}`. Good English defaults: `af_heart`, `af_bella`, `am_michael`, `bf_emma`, `bm_george`. Voices can be blended, e.g. `"af_heart+af_bella"`.
- Health: `GET /health`. Built-in UI: `http://127.0.0.1:8880/web`. API docs: `http://127.0.0.1:8880/docs`.

### The silent lead, and why the agent trims it

For some inputs Kokoro returns about 0.7 s of speech-free audio *before* the speech: a burst
rising to roughly rms 99 within 100 ms, then decaying to zero over half a second (peak ~2% of
full scale). It is deterministic per text and, measured across 12 texts, appears only with the
fine-tuned `am_morgan` voice -- `af_heart` (50-64 ms of lead) and `bm_george` (50-59 ms) never
show it. Since the fine-tuned `kokoro-v1_0.pth` is mounted for every voice, the artifact belongs
to the `am_morgan.pt` voice pack, not the model weights. A Kokoro voice pack is a table of style
vectors indexed by the input's phoneme count, so a pack with poorly conditioned low rows misfires
on exactly the short inputs the agent sends.

That matters more than it sounds, because `StreamAdapter` issues one synthesize request per
sentence batch and the pacer's first batch is always a single sentence. So the artifact lands at
the start of every reply, and often every sentence: one four-sentence reply measured 7.907 s as a
single direct request against 8.825 s through the pipeline.

The region carries no speech at all -- our own STT transcribes it as `""` even amplified 24x -- so
`happy_voice/tts_trim.py` in the voice agent drops it, keeping a 30 ms pad with a 5 ms fade-in.
The onset threshold (rms 180 over a 10 ms window) sits between the loudest artifact window
measured, 133, and the quietest speech onset, 235; anything the search cannot positively identify
as pre-speech is passed through whole. Set `TTS_TRIM_LEAD=0` to disable it. The real fix is to
re-extract `am_morgan.pt` from clean reference clips in the `mf-morgan` project; the trimmer is
voice-agnostic and costs nothing once that happens.

## LLM: vLLM (`LLM_BASE_URL`)

The worker on prep-air uses `LLM_BASE_URL=http://192.168.2.72:8904/v1` (the gateway's LAN
listener, prep-air's key) and `LLM_MODEL=coder-voice`. On prep-ml, `voice-smoke` and `voice-try`
read `VOICE_LLM_BASE_URL` / `VOICE_LLM_MODEL` from `.env.voice` (default the loopback gateway,
`http://127.0.0.1:8903/v1`, model `coder`). The tier notes below were measured on prep-ml.

OpenAI Chat Completions. The host's coder stack was split into two tiers behind a gateway on
2026-10-28:

| Port | Served name | What it is | Notes |
|---|---|---|---|
| 9080 | `coder-dense` | Qwen3.8-27B FP8, TP=2, GPUs 2+3 | what plain `coder` used to be; ~90 tok/s decode |
| 9081 | `coder-moe` | Qwen3.6-35B-A3B int4 (~3B active), TP=1 on GPU 1, `--max-num-seqs 1` | ~178 tok/s decode |
| 8903 | `coder` (virtual) | agentgateway + the `vllm-sr-router` ExtProc classifier on gRPC 50051 | **what voice uses**; routes each turn to a tier and fails over |

Default model **`coder`** at the gateway (host service, no API key; keep `max_tokens` modest -- the
worker uses 250). Three things follow from pointing at 8903 rather than a tier port:

- **No failover in the agent.** Each virtual model in `agentgateway/config.yaml` carries its own
  failover list -- its own tier at priority 0, the other as spillover -- and a refused connection
  counts unhealthy the same as a 5xx. Pinning a tier is what made voice mute on 2026-10-28: the
  pinned `coder-moe` restarted six times while being tuned, and every turn died on connect with
  `ConnectError: All connection attempts failed`, closing the session unrecoverable.
- **The prefix warm-up is now best-effort.** The classifier routes per turn, so
  `happy_voice/warmup.py` can warm a tier the turn does not land on. A lost optimization, bounded by
  `WARMUP_TURN_WAIT` (0.5 s), not a fault. Watch `coder-moe`'s `--max-num-seqs 1`: warm-up and turn
  cannot overlap there at all, and a coding agent on that tier blocks voice outright.
- **8903 is the only entrypoint.** The old `coder-tool-proxy` on 8899 (it appended a searxng tool
  to every request and forced `stream = False` upstream) is retired; Caddy's `/coder/*` goes
  straight to 8903, and the Macs reach the same gateway on its LAN listener (192.168.2.72:8904,
  per-Mac API key).

**The name `coder` alone 404s on both *tier* ports (9080, 9081).** When a turn fails with
`The model 'coder' does not exist` and the user reports "STT not working", this is why -- the STT is
fine and the agent simply has no LLM to answer with.

On prep-ml, `voice-status` and `voice-smoke` read `VOICE_LLM_BASE_URL` / `VOICE_LLM_MODEL` from
`.env.voice`. `.env.voice`'s plain `LLM_MODEL` / `LLM_SERVED_NAME` belong to the
opt-in `local-llm` container and the agent ignores them. Always send
`"chat_template_kwargs":{"enable_thinking":false}`. The notes below describe the optional local
`voice-llm` (`http://127.0.0.1:8000/v1`); tool calling and thinking work the same way on the coder
tiers.
Both Qwen chat templates reject a system message that is not first, so the worker folds later system
context into user messages.

- Tool calling: `--enable-auto-tool-choice --tool-call-parser qwen3_coder`. Pass `tools` in the standard OpenAI format and get back standard `tool_calls` deltas when streaming.
- Thinking is **off** by default (`--default-chat-template-kwargs '{"enable_thinking": false}'`, with `--reasoning-parser qwen3`). To turn it on for one request, send `"chat_template_kwargs":{"enable_thinking":true}`; any reasoning is then split out of `content` into the reasoning field (`reasoning_content`/`reasoning`, depending on the vLLM version).
- Context: 32768 tokens (`LLM_MAX_MODEL_LEN`). Prefix caching is on, so keep the system prompt stable.
- Health: `GET /health`, `GET /v1/models`.

Tool schema used by the smoke test (copy for the agent):
```json
{"type":"function","function":{"name":"sendMessageToSession",
  "description":"Send a message to a coding agent session on the user's machine.",
  "parameters":{"type":"object","properties":{
    "sessionId":{"type":"string","description":"ID of the target session"},
    "message":{"type":"string","description":"The message to send, phrased as an instruction to the coding agent"}},
  "required":["sessionId","message"]}}}
```
Result: `sendMessageToSession({"sessionId":"sess_42","message":"List the files in the src directory."})`.

## Measured latencies (2026-10-25, the prep-ml services, single request)

| Stage | Result |
|---|---|
| LiveKit token join, local `ws://127.0.0.1:7880` | 0.7 s to connect, then 3 ms to publish an audio track |
| TTS time to first audio byte (streamed PCM) | 106-165 ms, flat from 1 to 20 sentences |
| TTS throughput | 105.6 s of audio in 1.35 s (RTF ~0.013) |
| STT partial lag behind real-time audio | avg 55 ms, max 82 ms (160 ms chunks); bf16 2026-10-26: avg 43 ms, max 64 ms |
| STT final after `flush` (end of audio) | ~80-110 ms; bf16 2026-10-26: avg 95 ms, max 114 ms |
| STT accuracy on TTS sample | 0% WER streaming |
| STT whole file (4.7 s) | 144 ms |
| LLM time to first token (71-token prompt) | 81 ms |
| LLM tool call: first delta / complete | 272 ms / 507 ms |
| LLM decode speed | ~168 tok/s |

With `coder-dense` (2026-10-28): tool call first delta 622 ms, ~90 tok/s decode, occasional
multi-second stalls when both of its `MAX_SEQS=2` slots are busy.

With `coder-moe` (2026-10-28): ~178 tok/s decode, and tool calls do work on the int4 tier. A cold
prefix cache is expensive there -- the first tool call measured an 11.5 s first delta -- so the
warm-up matters more, not less. The old worker's fake-app e2e (since removed): 14/14, p50 first
audio 1959 ms over four turns (`coder-dense` the same day: 2083 ms).

Full conversation through that fake-app e2e (Kokoro speech in, end of user speech -> first agent
audio, including VAD silence 0.5 s and the turn detector): p50 1.84-2.11 s, max 2.46 s over 3 runs
on `coder` (tool turns ~1.7-1.9 s because the app's scripted tool replies are spoken without a
second LLM call). On the old local `voice-llm` it was p50 ~1.4 s with VAD silence 0.35 s.

So the expected service time from end of speech to first audio is roughly STT final (~100 ms) +
LLM time to the first sentence (~150-300 ms) + TTS first byte (~140 ms), plus the turn detector's
end-of-turn delay. The `make voice-try` page's Chat section measures this end to end in a browser.

## Test page (`make voice-try`)

`selfhost/voice-test/` is an aiohttp server bound to **127.0.0.1:8897 only** (`VOICE_TRY_PORT`; it
was 8899 until the host's agentgateway took that port). It serves `index.html` and proxies
`/api/tts/voices`, `/api/tts/speech`, `/api/stt/health`, `/api/stt/stream` (WS) and `/api/llm/chat`
so a single tunnel is enough: `ssh -L 8897:127.0.0.1:8897 prep@<host>`, then open `http://localhost:8897`
(localhost counts as a secure context, so the microphone works).
