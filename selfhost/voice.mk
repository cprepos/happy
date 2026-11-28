# Voice test targets. Included from selfhost/Makefile via `-include voice.mk`, but also usable
# directly: `make -f voice.mk voice-status`. Every voice service runs on prep-air (selfhost/mac-voice).
#
#   make voice-status  health of prep-air's livekit/stt/tts/agent and the LLM
#   make voice-smoke   end-to-end smoke test of every service (see scripts/voice-smoke.sh)
#   make voice-agent-e2e-el  conversation against the running worker, acting as the ElevenLabs Swift SDK
#                          (tests/e2e_elevenlabs_sdk.py); VOICE_AGENT_E2E_EL_ARGS="--scenario compaction ..."
#   make voice-agent-test  the worker's unit tests (tests/test_units.py, no services needed);
#                          VOICE_AGENT_TEST_ARGS=... extra pytest flags, e.g. "-k compaction"
#   make voice-tts-lead-sweep  measure Kokoro's pre-speech lead per voice (tests/tts_lead_sweep.py)
#
# The tests and voice-smoke take the LiveKit key pair from elevenlabs-server's env file
# (VOICE_ENV, default selfhost/.env; only LIVEKIT_* is read) and the service URLs below.

VOICE_DIR := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))
VOICE_ENV ?= $(VOICE_DIR)/.env
# LiveKit, STT, TTS and the voice agent worker (com.happy.voice-agent-el) run on prep-air (selfhost/mac-voice). voice-status
# probes it over the LAN and checks the launchd jobs over ssh (an operator check, not the app).
VOICE_MAC ?= 192.168.2.56
VOICE_MAC_SSH ?= prep-air
TTS_URL ?= http://$(VOICE_MAC):8880/v1
STT_URL ?= ws://$(VOICE_MAC):8090/v1/stream
VOICE_SMOKE_LIVEKIT ?= http://$(VOICE_MAC):7880
VOICE_LLM_BASE_URL ?= http://127.0.0.1:8903/v1
VOICE_LLM_MODEL ?= coder-voice
export TTS_URL STT_URL VOICE_SMOKE_LIVEKIT VOICE_LLM_BASE_URL VOICE_LLM_MODEL

.PHONY: voice-env-check voice-status voice-smoke voice-agent-e2e-el voice-agent-venv voice-tts-lead-sweep voice-agent-test

voice-env-check:
	@[ -f "$(VOICE_ENV)" ] || { echo "missing $(VOICE_ENV): the tests need LIVEKIT_API_KEY/LIVEKIT_API_SECRET (elevenlabs-server's selfhost/.env), or set VOICE_ENV=..."; exit 1; }

voice-status:
	@check() { printf '%-8s %-32s ' "$$1" "$$2"; out=$$(curl -fsS -m 3 "$$2" 2>/dev/null) && echo "OK $$(echo "$$out" | head -c 120)" || echo "DOWN"; }; \
	check livekit http://$(VOICE_MAC):7880/; \
	check stt  http://$(VOICE_MAC):8090/health; \
	check tts  http://$(VOICE_MAC):8880/health; \
	check llm  $(VOICE_LLM_BASE_URL)/models
	@printf '%-8s %-32s ' agent "$(VOICE_MAC_SSH):com.happy.voice-agent-el"; \
	ssh -o BatchMode=yes -o ConnectTimeout=5 $(VOICE_MAC_SSH) \
	  'launchctl print gui/$$(id -u)/com.happy.voice-agent-el 2>/dev/null | grep -qE "^[[:space:]]+state = running" && curl -fsS -m 3 http://127.0.0.1:8792/ >/dev/null && echo OK || echo DOWN' 2>/dev/null || echo "DOWN (ssh)"
	@printf '%-8s %-32s ' lk-job "$(VOICE_MAC_SSH):com.happy.livekit"; \
	ssh -o BatchMode=yes -o ConnectTimeout=5 $(VOICE_MAC_SSH) \
	  'launchctl print gui/$$(id -u)/com.happy.livekit 2>/dev/null | grep -qE "^[[:space:]]+state = running" && echo OK || echo DOWN' 2>/dev/null || echo "DOWN (ssh)"

voice-smoke: voice-env-check
	@VOICE_ENV_FILE="$(VOICE_ENV)" bash $(VOICE_DIR)/scripts/voice-smoke.sh

# --- voice agent worker (packages/happy-voice-agent) ---
VOICE_AGENT_DIR := $(abspath $(VOICE_DIR)/../packages/happy-voice-agent)
VOICE_AGENT_VENV ?= $(HOME)/.cache/happy-voice-agent-e2e-venv

voice-agent-venv:
	@if [ ! -x "$(VOICE_AGENT_VENV)/bin/python" ]; then \
		echo "== creating $(VOICE_AGENT_VENV)"; \
		if command -v uv >/dev/null 2>&1; then uv venv -q -p 3.12 "$(VOICE_AGENT_VENV)" && uv pip install -q -p "$(VOICE_AGENT_VENV)/bin/python" -r $(VOICE_AGENT_DIR)/requirements.txt; \
		else python3 -m venv "$(VOICE_AGENT_VENV)" && "$(VOICE_AGENT_VENV)/bin/pip" install -q -r $(VOICE_AGENT_DIR)/requirements.txt; fi; \
	fi

# Unit tests in the same venv. pytest is not a worker requirement, so it is added here once
# (with uv when it is on PATH or in ~/.local/bin, as a uv-made venv has no pip).
# tests/test_units.py puts the package root on sys.path itself; -I keeps the caller's cwd and
# environment out of the imports.
VOICE_AGENT_PYTEST ?= pytest==8.3.5
VOICE_AGENT_TEST_ARGS ?=
voice-agent-test: voice-agent-venv
	@if ! "$(VOICE_AGENT_VENV)/bin/python" -I -c "import pytest" >/dev/null 2>&1; then \
		echo "== installing $(VOICE_AGENT_PYTEST) into $(VOICE_AGENT_VENV)"; \
		if command -v uv >/dev/null 2>&1; then uv pip install -q -p "$(VOICE_AGENT_VENV)/bin/python" "$(VOICE_AGENT_PYTEST)"; \
		elif [ -x "$(HOME)/.local/bin/uv" ]; then "$(HOME)/.local/bin/uv" pip install -q -p "$(VOICE_AGENT_VENV)/bin/python" "$(VOICE_AGENT_PYTEST)"; \
		else "$(VOICE_AGENT_VENV)/bin/python" -m ensurepip -q 2>/dev/null; "$(VOICE_AGENT_VENV)/bin/python" -m pip install -q "$(VOICE_AGENT_PYTEST)"; fi; \
	fi
	cd $(VOICE_AGENT_DIR) && "$(VOICE_AGENT_VENV)/bin/python" -I -m pytest -q -p no:cacheprovider tests/test_units.py $(VOICE_AGENT_TEST_ARGS)

# e.g. make voice-agent-e2e-el VOICE_AGENT_E2E_EL_ARGS="--livekit ws://192.168.2.56:7880"
VOICE_AGENT_E2E_EL_ARGS ?=
# VOICE_AGENT_E2E_EL_TOKEN_URL=<apiEndpoint> takes the token from the ElevenLabs-compatible server
# the SDK way and connects LiveKit through it (make elevenlabs-server-e2e, elevenlabs.mk).
VOICE_AGENT_E2E_EL_TOKEN_URL ?=
voice-agent-e2e-el: voice-env-check voice-agent-venv
	"$(VOICE_AGENT_VENV)/bin/python" $(VOICE_AGENT_DIR)/tests/e2e_elevenlabs_sdk.py --env $(VOICE_ENV) $(if $(VOICE_AGENT_E2E_EL_TOKEN_URL),--token-url $(VOICE_AGENT_E2E_EL_TOKEN_URL)) $(VOICE_AGENT_E2E_EL_ARGS)

# Measures the speech-free lead Kokoro puts in front of a segment, per voice and text: where
# happy_voice/tts_trim.py's thresholds come from. Needs the tts service up, nothing else.
# e.g. make voice-tts-lead-sweep VOICE_TTS_SWEEP_ARGS="--voice am_morgan --trace"
VOICE_TTS_SWEEP_ARGS ?=
voice-tts-lead-sweep: voice-agent-venv
	"$(VOICE_AGENT_VENV)/bin/python" $(VOICE_AGENT_DIR)/tests/tts_lead_sweep.py --env $(VOICE_ENV) $(VOICE_TTS_SWEEP_ARGS)
