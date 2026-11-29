# The hive (addons): install the happy code the hive's (prep-ml's) happy-cli
# daemon runs, committed or not, on every node. Included from selfhost/Makefile.
# The work is in hive/hive.sh (hive side), hive/node-apply.sh and
# hive/node-repoint.sh (piped to each node over ssh as bash 3.2 scripts) and
# hive/hive-agent.mjs (per-host status and chat relaunch, run with the host's own
# node and credentials; never prints a token or key).
#
#   make hive-status                 each node's running snapshot vs the hive's, daemon pid and
#                                    path, online, and its chats (idle/busy)
#   make hive-build                  DRY_RUN=1 (the default) prints the plan. DRY_RUN=0 (or CONFIRM=1)
#                                    snapshots the source checkout (HIVE_SRC) and builds it on the hive
#                                    into ~/happy-hive/<id>/ the way a node does (pnpm install
#                                    --frozen-lockfile, tsc --noEmit, npx pkgroll, never pnpm build),
#                                    stamps it, then switches ~/happy-hive/current. The checkout's own
#                                    dist is never touched; the hive daemon moves at hive-repoint.
#   make hive-rollout                DRY_RUN=1 (the default) prints every node's steps. DRY_RUN=0
#                                    builds the snapshot into ~/happy-hive/<id>/ on each node
#                                    (fetch from the hive over ssh, patch, pnpm install
#                                    --frozen-lockfile, tsc --noEmit, npx pkgroll, stamp, --version
#                                    smoke test), then switches ~/happy-hive/current (SWITCH=0: not).
#                                    Never touches a node's ~/happy or its daemon. CHATS=1 adds the
#                                    read-only chat relaunch plan.
#   make hive-repoint CONFIRM=1      back up each node's unit/plist to ~/happy/trash/<ts>_hive-repoint/,
#                                    point it at ~/happy-hive/current, restart the daemon (chats stay).
#                                    NODES may name the hive (prep-ml): its unit and ~/.local/bin/happy.
#   make hive-server                 DRY_RUN=1 (the default) prints the plan. DRY_RUN=0 runs
#                                    make server-rs-build (the image; nothing restarts) and make
#                                    server-rs (recreates happy-server-rs only if the image changed),
#                                    then checks healthy, GET /health and that every daemon reconnects.
#   make hive-services CONFIRM=1     restart, from the snapshot, every long-running service a host runs from
#                                    this repo besides the daemon (hive/node-services.sh), only where its code
#                                    changed, then check each is healthy and on the new code; stops at the
#                                    first failure. The hive (NODES may omit it; it is always included): the
#                                    happy-browser containers docker-proxy, launcher, controller, browser-node,
#                                    bridge (bind mounts of this checkout, which must be the snapshot; the
#                                    bridge through browser-bridge-restart; a changed compose config recreates
#                                    the service). A Mac node: com.happy.livekit, voice-stt, voice-tts and
#                                    voice-agent, their plists (backed up to ~/happy/trash/<ts>_hive-services/)
#                                    pointed at ~/happy-hive/<id>, changed requirements installed with uv into
#                                    the venvs they keep in ~/happy. Skipped, and listed in the output: chats
#                                    and the CLI daemon (other steps), per-chat browser pods (a restart ends a
#                                    chat's browser), happy-filler (a reviewed release as its own account:
#                                    filler-install), and what is not built from this repo (vaultwarden,
#                                    agentgateway, the upstream happy-agent, llama-server, Homebrew livekit).
#                                    Without CONFIRM=1: the plan.
#   make hive-relaunch-chats CONFIRM=1
#                                    SIGTERM each idle chat still on older code and resume it in
#                                    place with resume-happy-session; never HIVE_PROTECT's session
#   make update-all                  everything, as one detached job (setsid nohup, own process group;
#                                    it survives the calling chat, the hive daemon and the server
#                                    restarting). Prints its pid and log, exits 0. In order, stopping at
#                                    the first failure: hive-build, hive-repoint of the hive, hive-server,
#                                    hive-rollout + hive-repoint of NODES, hive-services (the hive and
#                                    NODES), hive-relaunch-chats on the hive and NODES, hive-status. Then it writes ~/.happy/hive-update/
#                                    last.json and, last of all, hands the chat that ran it (its process
#                                    ancestry) to a detached helper that relaunches it (SELF=0: not).
#                                    Log ~/.happy/logs/hive-update-<ts>.log (newest: hive-update-current).
#                                    DRY_RUN=1 runs the same job as a plan: nothing built or restarted.
#                                    FOREGROUND=1 runs it inline. One run at a time (a lock).
#   make update-all-status           running or not, its step and log tail, or the last run's summary
#   make update-all-wait             block until the running job ends; exit with its exit code
#
# Variables: NODES (default "prep-air prep-max"), DRY_RUN, SWITCH, CHATS, CONFIRM, SELF (default 1),
# HIVE_TERMINAL_WATCH (seconds hive-repoint watches a restarted daemon; default 60),
# FOREGROUND, HIVE_PROTECT (opt-in, empty: session ids never relaunched),
# HIVE_UNSTAMPED_OK=1 (roll out the hive's tree without a stamp), HIVE_SCOPE / HIVE_EXCLUDE (what
# the snapshot patch covers), HIVE_RELAUNCH_ALL=1 (relaunch idle chats whatever code they run).

HIVE_MK_DIR := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
HIVE_SH := $(HIVE_MK_DIR)/hive/hive.sh

NODES ?= prep-air prep-max
DRY_RUN ?= 1
SWITCH ?= 1
CHATS ?= 0
CONFIRM ?= 0
SELF ?= 1
FOREGROUND ?= 0
HIVE_PROTECT ?=
HIVE_VARS = NODES="$(NODES)" DRY_RUN="$(DRY_RUN)" SWITCH="$(SWITCH)" CHATS="$(CHATS)" CONFIRM="$(CONFIRM)" \
	SELF="$(SELF)" FOREGROUND="$(FOREGROUND)" HIVE_PROTECT="$(HIVE_PROTECT)"
# update-all is real unless DRY_RUN is given on the command line or in the environment.
UPDATE_DRY_RUN = $(if $(filter command line environment,$(origin DRY_RUN)),$(DRY_RUN),0)

.PHONY: hive-status hive-snapshot hive-build hive-rollout hive-repoint hive-relaunch-chats hive-server hive-services \
	update-all update-all-status update-all-wait

hive-status:
	@$(HIVE_VARS) $(HIVE_SH) status

hive-snapshot:
	@$(HIVE_VARS) $(HIVE_SH) snapshot

hive-build:
	@$(HIVE_VARS) $(HIVE_SH) build

hive-rollout:
	@$(HIVE_VARS) $(HIVE_SH) rollout

hive-repoint:
	@$(HIVE_VARS) $(HIVE_SH) repoint

hive-relaunch-chats:
	@$(HIVE_VARS) $(HIVE_SH) relaunch

hive-server:
	@$(HIVE_VARS) $(HIVE_SH) server

hive-services:
	@$(HIVE_VARS) $(HIVE_SH) services

update-all:
	@$(HIVE_VARS) DRY_RUN="$(UPDATE_DRY_RUN)" SWITCH=1 CHATS=0 CONFIRM=0 $(HIVE_SH) update

update-all-status:
	@$(HIVE_VARS) $(HIVE_SH) update-status

update-all-wait:
	@$(HIVE_VARS) $(HIVE_SH) update-wait
