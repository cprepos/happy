# The hive (addons): install the happy code the hive's (prep-ml's) happy-cli
# daemon runs, committed or not, on every node. Included from selfhost/Makefile.
# The work is in hive/hive.sh (hive side), hive/node-apply.sh and
# hive/node-repoint.sh (piped to each node over ssh as bash 3.2 scripts) and
# hive/hive-agent.mjs (per-host status and chat relaunch, run with the host's own
# node and credentials; never prints a token or key).
#
#   make hive-status                 each node's running snapshot vs the hive's, daemon pid and
#                                    path, online, and its chats (idle/busy)
#   make hive-build CONFIRM=1        build the hive daemon's checkout in place (npx tsc --noEmit +
#                                    npx pkgroll, never pnpm build) and write dist/hive-stamp.json.
#                                    The supervised hive daemon restarts itself onto the new bundle.
#   make hive-rollout                DRY_RUN=1 (the default) prints every node's steps. DRY_RUN=0
#                                    builds the snapshot into ~/happy-hive/<id>/ on each node
#                                    (fetch from the hive over ssh, patch, pnpm install
#                                    --frozen-lockfile, tsc --noEmit, npx pkgroll, stamp, --version
#                                    smoke test), then switches ~/happy-hive/current (SWITCH=0: not).
#                                    Never touches a node's ~/happy or its daemon. CHATS=1 adds the
#                                    read-only chat relaunch plan.
#   make hive-repoint CONFIRM=1      back up each node's unit/plist to ~/happy/trash/<ts>_hive-repoint/,
#                                    point it at ~/happy-hive/current, restart the daemon (chats stay)
#   make hive-relaunch-chats CONFIRM=1
#                                    SIGTERM each idle chat still on older code and resume it in
#                                    place with resume-happy-session; never HIVE_PROTECT's session
#   make update-all                  all three in one go on NODES: hive-rollout DRY_RUN=0
#                                    HIVE_UNSTAMPED_OK=1, hive-repoint and hive-relaunch-chats with
#                                    CONFIRM=1, then hive-status. Stops at the first failure.
#
# Variables: NODES (default "prep-air prep-max"), DRY_RUN, SWITCH, CHATS, CONFIRM, HIVE_PROTECT,
# HIVE_UNSTAMPED_OK=1 (roll out the hive's tree without a stamp), HIVE_SCOPE / HIVE_EXCLUDE (what
# the snapshot patch covers), HIVE_RELAUNCH_ALL=1 (relaunch idle chats whatever code they run).

HIVE_MK_DIR := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
HIVE_SH := $(HIVE_MK_DIR)/hive/hive.sh

NODES ?= prep-air prep-max
DRY_RUN ?= 1
SWITCH ?= 1
CHATS ?= 0
CONFIRM ?= 0
HIVE_VARS = NODES="$(NODES)" DRY_RUN="$(DRY_RUN)" SWITCH="$(SWITCH)" CHATS="$(CHATS)" CONFIRM="$(CONFIRM)"

.PHONY: hive-status hive-snapshot hive-build hive-rollout hive-repoint hive-relaunch-chats update-all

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

update-all:
	@NODES="$(NODES)" DRY_RUN=0 SWITCH=1 CHATS=0 CONFIRM=0 HIVE_UNSTAMPED_OK=1 $(HIVE_SH) rollout
	@NODES="$(NODES)" DRY_RUN=0 SWITCH=1 CHATS=0 CONFIRM=1 $(HIVE_SH) repoint
	@NODES="$(NODES)" DRY_RUN=0 SWITCH=1 CHATS=0 CONFIRM=1 $(HIVE_SH) relaunch
	@NODES="$(NODES)" $(HIVE_SH) status
