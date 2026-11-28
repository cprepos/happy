"""Shared helpers for the voice agent end-to-end tests (e2e_elevenlabs_sdk.py, tts_lead_sweep.py).

A paced microphone track, Kokoro synthesis of test utterances, the env file reader, transcript
similarity and a PASS/FAIL tally.
"""

from __future__ import annotations

import asyncio
import difflib
import re
import time
from pathlib import Path

import aiohttp
import numpy as np
from livekit import rtc

HERE = Path(__file__).resolve().parent
# elevenlabs-server's env file: the tests take the LiveKit key pair from it (same pair as the worker).
# Service URLs come from flags or the environment (selfhost/voice.mk exports prep-air's).
DEFAULT_ENV = HERE.parents[2] / "selfhost" / ".env"

SR_IN = 24000  # Kokoro PCM rate; published as is
FRAME_MS = 10
MIC_QUEUE_MS = 400
MIC_CUSHION_S = 0.2
SPEECH_RMS = 400  # int16 RMS above which a received agent frame counts as speech


def load_env(path: Path) -> dict[str, str]:
    if not path.is_file():
        raise SystemExit(
            f"missing env file {path}: it must hold LIVEKIT_API_KEY/LIVEKIT_API_SECRET "
            "(elevenlabs-server's selfhost/.env); pass --env to use another"
        )
    env: dict[str, str] = {}
    for line in path.read_text().splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        env[k.strip()] = v.strip().strip('"').strip("'")
    return env


def norm_words(s: str) -> list[str]:
    # STT freely contracts/expands ("what is" <-> "what's"); normalize both sides.
    s = s.lower()
    s = re.sub(r"(\w+)n't", r"\1 not", s)
    s = re.sub(r"(\w+)'\s*s\b", r"\1 is", s)
    s = re.sub(r"(\w+)'\s*re\b", r"\1 are", s)
    s = re.sub(r"(\w+)'\s*ll\b", r"\1 will", s)
    return re.sub(r"[^a-z0-9 ]+", " ", s).split()


def similarity(a: str, b: str) -> float:
    return difflib.SequenceMatcher(None, norm_words(a), norm_words(b)).ratio()


async def synthesize(http: aiohttp.ClientSession, tts_url: str, text: str, voice: str) -> np.ndarray:
    async with http.post(
        f"{tts_url}/audio/speech",
        json={"model": "kokoro", "input": text, "voice": voice, "response_format": "pcm", "stream": False},
        timeout=aiohttp.ClientTimeout(total=60),
    ) as r:
        r.raise_for_status()
        pcm = await r.read()
    return np.frombuffer(pcm, dtype=np.int16).copy()


class Mic:
    """Publishes a continuous mono track: silence unless an utterance is playing, paced in real time."""

    def __init__(self) -> None:
        self.source = rtc.AudioSource(SR_IN, 1, queue_size_ms=MIC_QUEUE_MS)
        self._queue: asyncio.Queue[tuple[np.ndarray, asyncio.Future]] = asyncio.Queue()
        self._task: asyncio.Task | None = None

    def start(self) -> None:
        self._task = asyncio.create_task(self._run())

    async def _run(self) -> None:
        n = SR_IN * FRAME_MS // 1000
        silence = np.zeros(n, dtype=np.int16)
        current: np.ndarray | None = None
        pos = 0
        fut: asyncio.Future | None = None
        while True:
            if current is None and not self._queue.empty():
                current, fut = self._queue.get_nowait()
                pos = 0
            if current is not None:
                chunk = current[pos : pos + n]
                if len(chunk) < n:
                    chunk = np.concatenate([chunk, np.zeros(n - len(chunk), dtype=np.int16)])
                pos += n
            else:
                chunk = silence
            frame = rtc.AudioFrame(chunk.tobytes(), SR_IN, 1, n)
            await self.source.capture_frame(frame)
            if current is not None and pos >= len(current):
                current = None
                if fut and not fut.done():
                    # the last frame is queued; it plays out after what is still buffered
                    fut.set_result(time.time() + self.source.queued_duration)
            # Keep a cushion of buffered audio so event-loop hiccups never starve the track
            # (an underrun turns into a silent gap that splits the utterance for the VAD).
            excess = self.source.queued_duration - MIC_CUSHION_S
            if excess > 0:
                await asyncio.sleep(excess)

    async def say(self, pcm: np.ndarray) -> float:
        """Plays pcm; returns the wall time of the end of speech (last loud sample)."""
        fut = asyncio.get_running_loop().create_future()
        await self._queue.put((pcm, fut))
        end_of_buffer = await fut
        # trailing quiet samples of the TTS clip
        loud = np.nonzero(np.abs(pcm) > 300)[0]
        tail = (len(pcm) - (loud[-1] if len(loud) else len(pcm))) / SR_IN
        return end_of_buffer - tail


class Checks:
    def __init__(self) -> None:
        self.results: list[tuple[str, bool, str]] = []

    def check(self, name: str, ok: bool, detail: str = "") -> bool:
        self.results.append((name, ok, detail))
        print(f"[{'PASS' if ok else 'FAIL'}] {name}{(': ' + detail) if detail else ''}", flush=True)
        return ok
