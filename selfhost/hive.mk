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
#                                    make server-rs-build with HAPPY_SERVER_RS_CONTEXT=~/happy-hive/<id>
#                                    (the image from the snapshot tree; nothing restarts) and make
#                                    server-rs-recreate (always a new happy-server-rs container), then
#                                    checks healthy, GET /health, that it runs the image just built,
#                                    and that every daemon reconnects.
#   make hive-services CONFIRM=1     restart, from the snapshot, every long-running service a host runs from
#                                    this repo besides the daemon (hive/node-services.sh), then check each is
#                                    healthy and on the new code; stops at the first failure. A Mac node:
#                                    only where its code changed: com.happy.livekit, voice-stt, voice-tts and
#                                    voice-agent, their plists (backed up to ~/happy/trash/<ts>_hive-services/)
#                                    pointed at ~/happy-hive/<id>, changed requirements installed with uv into
#                                    the venvs they keep in ~/happy. The hive (NODES may omit it; it is always
#                                    included): the browser stack (bind mounts of this checkout, which must be
#                                    the snapshot). BROWSER_RESTART=always (the default) restarts all of it,
#                                    gracefully, one piece at a time: docker-proxy, launcher, controller,
#                                    browser-node, bridge, then every per-chat pod. Each waits until it is idle
#                                    (at most 120 s; no browser call in flight, no takeover or approval pending,
#                                    no live view open, no pod starting or stopping, no session in the shared
#                                    browser) and is otherwise left running and reported "deferred: busy",
#                                    never forced. The bridge goes through browser-bridge-restart, then is
#                                    checked to show the same pods, chats and session ids and to answer a new
#                                    stdio MCP client (the running ones and the LAN gateway's reconnect on
#                                    their own). A pod is recreated under the same name, chat and agent
#                                    instance id on its profile dir (cookies, logins), its login saved first;
#                                    its session comes back under the same id with the same tabs and the same
#                                    tab in front, so the next browser call and the live link keep working.
#                                    Last, the upstream happy-agent's own browser MCP server (this repo's
#                                    mcp.mjs, kept running for weeks; without this its chats' browser results
#                                    lack the box the app routes by): once the agent has no run under way, a
#                                    SIGTERM, and the agent starts it again on the current code.
#                                    BROWSER_RESTART=changed: only the containers whose code or compose config
#                                    changed, no pod, and the agent's MCP server only if older than the
#                                    code. What runs where is hive/services.reg: also the stdio MCP servers
#                                    of the agent and of agentgateway (SIGTERM once idle; agentgateway
#                                    respawns them; agentgateway itself is never restarted, only reported
#                                    as external), vaultwarden, the happy-filler review
#                                    gate (NOT READY with the filler-install command until installed), and
#                                    on every node the MCP gateway client (installed from the snapshot,
#                                    then probed against the LAN gateway), and on every host the Happy Agent
#                                    daemon: a bounded happy-agent drain (AGENT_WAIT s), the build from
#                                    dist/bin (scp from the hive on a node; the old binary to
#                                    ~/happy/trash/<ts>_happy-agent/), then a restart (the hive: a new
#                                    container from happy-agent/run-container.sh, --init and --pid host; a
#                                    Linux node: systemctl --user; a Mac: launchctl kickstart), checked for
#                                    -v, status, its ports and its stdio children. Still busy after the drain
#                                    wait: NOT READY, and a detached finisher restarts it once drained (a
#                                    draining daemon takes no new work). A piece still busy after its wait
#                                    is left running and reported NOT READY (host, piece, why); FORCE=1
#                                    restarts it anyway (never SIGKILL). ONLY="svc ..." restricts the run to
#                                    those registry services. Without CONFIRM=1: the plan.
#   make hive-ready                  read-only: every host's readiness table (host, service, status, code,
#                                    started, health, note) from services.reg, then READY or NOT READY with
#                                    (host, piece, why); exits 1 when NOT READY. Not built from this repo
#                                    (postgres, vllm-sr-router, agentgateway, llama/vLLM, Homebrew
#                                    livekit): status external.
#   make hive-browser-restart CONFIRM=1 [BROWSER_ONLY="launcher bridge pod-3"]
#                                    the hive's browser stack alone, as hive-services restarts it
#                                    (BROWSER_RESTART=always, gracefully), from this checkout and with no
#                                    snapshot check; run it on the hive. BROWSER_ONLY: only those pieces
#                                    (docker-proxy launcher controller browser-node bridge pod-<slot> agent-mcp).
#                                    Without CONFIRM=1: the plan.
#   make hive-relaunch-chats CONFIRM=1
#                                    SIGTERM each idle chat still on older code and resume it in
#                                    place with resume-happy-session; never HIVE_PROTECT's session
#   make update-all                  everything, as one detached job (setsid nohup, own process group;
#                                    it survives the calling chat, the hive daemon and the server
#                                    restarting). Prints its pid and log, exits 0. First the up-front list:
#                                    every step and, per host, every service of services.reg. Then, in
#                                    order, stopping at the first failure: hive-build, agent-build (make
#                                    agent-build-all: both targets, skipped in seconds when unchanged),
#                                    hive-repoint of the hive, hive-server, hive-rollout + hive-repoint of
#                                    NODES, hive-services (the hive and NODES; the browser stack per
#                                    BROWSER_RESTART, gracefully by default), hive-relaunch-chats on the
#                                    hive and NODES (every idle chat), hive-status, a retry of every piece
#                                    left NOT READY, and hive-ready: READY, or NOT READY with (host, piece,
#                                    why) and exit 3 (make update-all-wait). Then it writes ~/.happy/hive-update/
#                                    last.json and, last of all, hands the chat that ran it (its process
#                                    ancestry) to a detached helper that relaunches it (SELF=0: not).
#                                    Log ~/.happy/logs/hive-update-<ts>.log (newest: hive-update-current).
#                                    DRY_RUN=1 runs the same job as a plan: nothing built or restarted.
#                                    FOREGROUND=1 runs it inline. One run at a time (a lock).
#   make update-all-status           running or not, its step and log tail, or the last run's summary
#   make update-all-wait             block until the running job ends; exit with its exit code
#
# Variables: NODES (default "prep-air prep-max"), DRY_RUN, SWITCH, CHATS, CONFIRM, SELF (default 1),
# FORCE (1: restart busy pieces without waiting for them to be idle), ONLY (registry services only),
# BROWSER_WAIT (seconds each piece may take to become idle; default 120), AGENT_WAIT (seconds the
# Happy Agent may take to drain; default 120), AGENT_FINISH (seconds its finisher waits; default 7200),
# BROWSER_RESTART (always, the default: the whole browser stack, each piece once idle; changed: only
# what changed, no per-chat pod),
# HIVE_TERMINAL_WATCH (seconds hive-repoint watches a restarted daemon; default 60),
# FOREGROUND, HIVE_PROTECT (opt-in, empty: session ids never relaunched),
# HIVE_UNSTAMPED_OK=1 (roll out the hive's tree without a stamp), HIVE_SCOPE / HIVE_EXCLUDE (what
# the snapshot patch covers), HIVE_RELAUNCH_ALL (default 1: relaunch every idle chat, whatever code it
# runs, so each reattaches its stdio MCP servers to the new code; 0: only chats on older code).

HIVE_MK_DIR := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
HIVE_SH := $(HIVE_MK_DIR)/hive/hive.sh

include $(dir $(lastword $(MAKEFILE_LIST)))nodes.mk # the one list of nodes
DRY_RUN ?= 1
SWITCH ?= 1
CHATS ?= 0
CONFIRM ?= 0
SELF ?= 1
FOREGROUND ?= 0
HIVE_PROTECT ?=
BROWSER_RESTART ?= always
BROWSER_ONLY ?=
FORCE ?= 0
ONLY ?=
BROWSER_WAIT ?= 120
AGENT_WAIT ?= 120
AGENT_FINISH ?= 7200
HIVE_VARS = NODES="$(NODES)" DRY_RUN="$(DRY_RUN)" SWITCH="$(SWITCH)" CHATS="$(CHATS)" CONFIRM="$(CONFIRM)" \
	SELF="$(SELF)" FOREGROUND="$(FOREGROUND)" HIVE_PROTECT="$(HIVE_PROTECT)" BROWSER_RESTART="$(BROWSER_RESTART)" \
	FORCE="$(FORCE)" HIVE_ONLY="$(ONLY)" BROWSER_WAIT="$(BROWSER_WAIT)" AGENT_WAIT="$(AGENT_WAIT)" AGENT_FINISH="$(AGENT_FINISH)"
# update-all is real unless DRY_RUN is given on the command line or in the environment.
UPDATE_DRY_RUN = $(if $(filter command line environment,$(origin DRY_RUN)),$(DRY_RUN),0)

.PHONY: server-rs-recreate hive-status hive-snapshot hive-build hive-rollout hive-repoint hive-relaunch-chats hive-server hive-services hive-ready hive-browser-restart \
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

hive-ready:
	@$(HIVE_VARS) $(HIVE_SH) ready

hive-browser-restart:
	@HIVE_CONFIRM="$(CONFIRM)" HIVE_ROLE=hive HIVE_NODE_NAME="$$(hostname -s)" HIVE_SERVICES_SRC="$(abspath $(HIVE_MK_DIR)/..)" \
		HIVE_SELFHOST_DIR="$(HIVE_MK_DIR)" HIVE_BROWSER_RESTART="$(BROWSER_RESTART)" HIVE_BROWSER_ONLY="$(BROWSER_ONLY)" \
		HIVE_FORCE="$(FORCE)" HIVE_BROWSER_WAIT="$(BROWSER_WAIT)" \
		bash $(HIVE_MK_DIR)/hive/node-services.sh < /dev/null

# The Rust server, always on a new container (hive-server, after server-rs-build from the snapshot):
# postgres up (only recreated when its own config changed), then happy-server-rs force-recreated.
server-rs-recreate: env webapp-dir
	$(COMPOSE) stop happy-server
	$(COMPOSE_RS) up -d --wait --wait-timeout 180 postgres
	$(COMPOSE_RS) up -d --no-deps --force-recreate --wait --wait-timeout 180 happy-server-rs

update-all:
	@$(HIVE_VARS) DRY_RUN="$(UPDATE_DRY_RUN)" SWITCH=1 CHATS=0 CONFIRM=0 $(HIVE_SH) update

update-all-status:
	@$(HIVE_VARS) $(HIVE_SH) update-status

update-all-wait:
	@$(HIVE_VARS) $(HIVE_SH) update-wait
