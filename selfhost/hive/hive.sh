#!/usr/bin/env bash
# hive.sh: install the code the hive's daemon runs on every node (addons).
# Driven by selfhost/hive.mk; see the targets there. Runs on the hive (prep-ml).
#
#   hive.sh status
#   hive.sh snapshot                      print the snapshot of the source tree (HIVE_SRC)
#   hive.sh build      [DRY_RUN]          build the source tree into ~/happy-hive/<id>/ on the hive, stamp it,
#                                         switch the hive's ~/happy-hive/current (the checkout's dist is never touched)
#   hive.sh rollout    [NODES] [DRY_RUN] [CHATS] [SWITCH]
#   hive.sh repoint    CONFIRM=1 [NODES]  (NODES may name the hive itself)
#   hive.sh relaunch   CONFIRM=1 [NODES]  (NODES may name the hive itself)
#   hive.sh server     [DRY_RUN]          rebuild the hive's server from the snapshot tree and recreate it (make server-rs-build, server-rs-recreate)
#   hive.sh services   CONFIRM=1 [NODES]  restart each host's services from this repo onto the snapshot (node-services.sh)
#   hive.sh ready      [NODES]            the readiness table of every host (read-only); exit 1 when NOT READY
#   hive.sh update     [DRY_RUN] [SELF] [FOREGROUND]
#                                         everything, as one detached job (make update-all); see cmd_update_job
#   hive.sh update-status | update-wait
#
# The source is HIVE_SRC (default: this checkout, /home/prep/happy on the hive),
# whatever the hive daemon runs: once repointed, the hive's daemon runs
# ~/happy-hive/current like every node, and the checkout stays the source.
#
# A snapshot is the commit the source checkout is on plus one binary patch
# holding every tracked change and every untracked source file under the paths
# the happy-cli build reads (HIVE_SCOPE), minus HIVE_EXCLUDE. Its id is
# <commit:12>-<sha256(patch):12>. The patch is made against a throwaway index,
# so the checkout's own index is never touched (git add does write the blobs).
#
# What runs is what was built: `hive-build` writes dist/hive-stamp.json next to
# the bundle, and `hive-rollout` installs the stamped snapshot. Without a stamp
# it can only describe the tree as it is now, which is not necessarily what the
# daemon loaded; a real rollout of that needs HIVE_UNSTAMPED_OK=1.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DEFAULT="$(cd "$HERE/../.." && pwd)"
HIVE_HOST="${HIVE_HOST:-prep-ml}"
HIVE_STORE="${HIVE_STORE:-$HOME/happy-hive/snapshots}"
# The nodes come from selfhost/nodes.mk (hive.mk passes them); run directly, read the same file.
NODES="${NODES:-$(sed -nE 's/^NODES \?= (.*)$/\1/p' "$HERE/../nodes.mk")}"
DRY_RUN="${DRY_RUN:-1}"
CHATS="${CHATS:-0}"
SWITCH="${SWITCH:-1}"
CONFIRM="${CONFIRM:-0}"
# The hive's browser stack in the services step: always (every piece, each once idle) or changed.
BROWSER_RESTART="${BROWSER_RESTART:-always}"
case "$BROWSER_RESTART" in always|changed) ;; *) echo "BROWSER_RESTART must be always or changed, not $BROWSER_RESTART" >&2; exit 2 ;; esac
# Never relaunched, whatever its state: matched against the happy and the agent session id.
# Opt-in: empty by default, so every chat is covered (the calling chat last, unless SELF=0).
HIVE_PROTECT="${HIVE_PROTECT:-}"
HIVE_SRC="${HIVE_SRC:-$REPO_DEFAULT}"
SELF="${SELF:-1}"
FOREGROUND="${FOREGROUND:-0}"
UPDATE_DIR="${HIVE_UPDATE_DIR:-$HOME/.happy/hive-update}"
LOG_DIR="${HIVE_LOG_DIR:-$HOME/.happy/logs}"
SELFHOST_DIR="${HIVE_SELFHOST_DIR:-$(cd "$HERE/.." && pwd)}"
HIVE_SH="$HERE/hive.sh"
# The happy-cli build's inputs, the server's (Dockerfile.server copies scripts/, patches/,
# packages/happy-server and packages/happy-server-rs), and the code of the services hive-services
# restarts (the browser stack on the hive, the voice jobs on a Mac).
HIVE_SCOPE="${HIVE_SCOPE:-packages/happy-cli packages/happy-wire package.json pnpm-lock.yaml pnpm-workspace.yaml .npmrc patches scripts packages/*/package.json packages/happy-server packages/happy-server-rs Dockerfile.server .dockerignore browser-stack/browser browser-stack/client browser-stack/vault-mcp browser-stack/identity selfhost/mac-voice packages/happy-voice-agent}"
HIVE_EXCLUDE="${HIVE_EXCLUDE:-.env* *.pem *.key *.p8 *.p12 logs trash .dev node_modules dist packages/happy-app}"
SSH=(ssh -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=30)
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

say() { printf '%s\n' "$*"; }
die() { printf 'hive: %s\n' "$*" >&2; exit 1; }

# --- the hive daemon and its code ------------------------------------------------

hive_daemon_pid() {
    local pid
    pid="$(systemctl --user show -p MainPID --value happy-cli-daemon.service 2>/dev/null || true)"
    if [ -n "$pid" ] && [ "$pid" != 0 ] && grep -qs 'daemon' "/proc/$pid/cmdline" && grep -qs 'start-sync' "/proc/$pid/cmdline"; then
        echo "$pid"; return
    fi
    pgrep -u "$(id -u)" -f 'packages/happy-cli/dist/index.mjs daemon start-sync' | head -1
}

# The checkout the daemon's bundle lives in, read from the process itself.
hive_code_dir() {
    local pid args
    pid="$(hive_daemon_pid)"
    [ -n "$pid" ] || die "no happy-cli daemon running on the hive"
    args="$(tr '\0' ' ' < "/proc/$pid/cmdline")"
    [[ "$args" =~ ([^ ]+)/packages/happy-cli/dist/index\.mjs ]] || die "cannot find the code dir in: $args"
    readlink -f "${BASH_REMATCH[1]}"
}

# --- snapshots --------------------------------------------------------------------

# Writes $TMP/patch.diff and $TMP/manifest.json for the tree of $1; sets SNAP_*.
snapshot_tree() {
    local code="$1" repo idx
    repo="$(git -C "$code" rev-parse --show-toplevel 2>/dev/null)" || die "$code is not a git checkout; it has no tree to snapshot"
    SNAP_REPO="$repo"
    SNAP_COMMIT="$(git -C "$repo" rev-parse HEAD)"
    local -a scope=() exclude=()
    local p
    set -f
    for p in $HIVE_SCOPE; do scope+=(":(glob)$p"); done
    for p in $HIVE_EXCLUDE; do exclude+=(":(exclude,glob)**/$p" ":(exclude,glob)**/$p/**"); done
    set +f
    idx="$TMP/index"
    rm -f "$idx"
    GIT_INDEX_FILE="$idx" git -C "$repo" read-tree HEAD
    GIT_INDEX_FILE="$idx" git -C "$repo" add -A -- "${scope[@]}" "${exclude[@]}" 2>/dev/null
    GIT_INDEX_FILE="$idx" git -C "$repo" diff --cached --binary --full-index --no-color --no-ext-diff HEAD > "$TMP/patch.diff"
    GIT_INDEX_FILE="$idx" git -C "$repo" diff --cached --name-status --no-color HEAD > "$TMP/changes.txt"
    git -C "$repo" ls-files --others --exclude-standard -- "${scope[@]}" "${exclude[@]}" > "$TMP/untracked.txt"
    SNAP_PATCH_SHA="$(sha256sum "$TMP/patch.diff" | awk '{print $1}')"
    SNAP_ID="${SNAP_COMMIT:0:12}-${SNAP_PATCH_SHA:0:12}"
    SNAP_CHANGES="$(wc -l < "$TMP/changes.txt" | tr -d ' ')"
    SNAP_UNTRACKED="$(wc -l < "$TMP/untracked.txt" | tr -d ' ')"
    SNAP_ID="$SNAP_ID" SNAP_COMMIT="$SNAP_COMMIT" SNAP_PATCH_SHA="$SNAP_PATCH_SHA" SNAP_REPO="$repo" \
    SNAP_SCOPE="$HIVE_SCOPE" SNAP_EXCLUDE="$HIVE_EXCLUDE" TMPD="$TMP" node -e '
        const fs = require("fs"), e = process.env;
        const lines = (f) => fs.readFileSync(e.TMPD + "/" + f, "utf8").split("\n").filter(Boolean);
        const m = { id: e.SNAP_ID, commit: e.SNAP_COMMIT, patchSha256: e.SNAP_PATCH_SHA, hiveRepo: e.SNAP_REPO,
            scope: e.SNAP_SCOPE.split(" "), exclude: e.SNAP_EXCLUDE.split(" "),
            changes: lines("changes.txt"), untracked: lines("untracked.txt"), createdAt: new Date().toISOString() };
        fs.writeFileSync(e.TMPD + "/manifest.json", JSON.stringify(m, null, 2) + "\n");'
}

# The snapshot store on the hive: what nodes fetch. Never overwritten.
store_snapshot() {
    local d="$HIVE_STORE/$SNAP_ID"
    if [ -f "$d/patch.diff" ]; then
        [ "$(sha256sum "$d/patch.diff" | awk '{print $1}')" = "$SNAP_PATCH_SHA" ] || die "$d/patch.diff exists with another sha256"
        return
    fi
    mkdir -p "$d.tmp.$$"
    cp "$TMP/patch.diff" "$TMP/manifest.json" "$d.tmp.$$/"
    chmod 600 "$d.tmp.$$"/*
    mv "$d.tmp.$$" "$d"
    say "stored snapshot $SNAP_ID in $d"
}

stamp_of() { local f="$1/packages/happy-cli/dist/hive-stamp.json"; [ -f "$f" ] && jq -r '.id // empty' "$f" || true; }

# What hive-rollout installs: the stamped snapshot if there is one, else the tree.
load_stored() { # load_stored ID: that snapshot from the hive's store into $TMP, SNAP_* from its manifest
    cp "$HIVE_STORE/$1/patch.diff" "$HIVE_STORE/$1/manifest.json" "$TMP/"
    SNAP_ID="$1"
    SNAP_COMMIT="$(jq -r .commit "$TMP/manifest.json")"
    SNAP_PATCH_SHA="$(jq -r .patchSha256 "$TMP/manifest.json")"
}

resolve_snapshot() {
    local code stamped
    code="$(hive_code_dir)"
    HIVE_CODE="$code"
    stamped="$(stamp_of "$code")"
    snapshot_tree "$HIVE_SRC"
    TREE_ID="$SNAP_ID"
    if [ -n "${HIVE_SNAPSHOT_ID:-}" ]; then
        # update-all: the snapshot its hive-build step built (or, in a dry run, would build).
        SNAP_STAMPED=1
        if [ "$HIVE_SNAPSHOT_ID" = "$TREE_ID" ]; then
            SNAP_NOTE="the snapshot update-all's hive-build step builds from $HIVE_SRC"
        elif [ -f "$HIVE_STORE/$HIVE_SNAPSHOT_ID/manifest.json" ]; then
            load_stored "$HIVE_SNAPSHOT_ID"
            SNAP_NOTE="the snapshot update-all's hive-build step built (the tree has moved on since: $TREE_ID)"
        else
            die "snapshot $HIVE_SNAPSHOT_ID is neither the tree ($TREE_ID) nor in $HIVE_STORE"
        fi
        return
    fi
    if [ -n "$stamped" ]; then
        if [ "$stamped" != "$TREE_ID" ]; then
            [ -f "$HIVE_STORE/$stamped/manifest.json" ] || die "the daemon runs stamped snapshot $stamped, but $HIVE_STORE/$stamped is gone"
            load_stored "$stamped"
            SNAP_NOTE="stamped build the hive daemon runs ($code); $HIVE_SRC has moved on since: $TREE_ID (make update-all rolls that)"
        else
            SNAP_NOTE="stamped build the hive daemon runs ($code), same as $HIVE_SRC"
        fi
        SNAP_STAMPED=1
    else
        SNAP_STAMPED=0
        SNAP_NOTE="UNSTAMPED: the hive daemon runs $code, which has no dist/hive-stamp.json; this is $HIVE_SRC's tree now, not necessarily what the daemon loaded (make update-all builds and stamps it)"
    fi
}

# --- remote helpers ---------------------------------------------------------------

# Runs hive-agent.mjs on a host with its own node: the agent rides in a heredoc,
# so the host's stdin carries both the bash prelude and the script.
is_hive() { [ "$1" = "$HIVE_HOST" ] || [ "$1" = local ]; }

agent_script() { # agent_script HOST COMMAND [ARGS]
    local host="$1" cmd="$2" role=node self=""
    shift 2
    # The calling chats are pids on the hive: never hand them to another host.
    if is_hive "$host"; then role=hive; self="${HIVE_SELF_PIDS:-}"; fi
    cat <<EOF
export HIVE_PROTECT='$HIVE_PROTECT' HIVE_ROLE='$role' HIVE_NODE_NAME='$host' HIVE_LISTEN_MS='${HIVE_LISTEN_MS:-6000}' HIVE_SELF_PIDS='$self'
export HIVE_SELF_IDLE_WAIT='${HIVE_SELF_IDLE_WAIT:-300}' HIVE_SELF_DELAY='${HIVE_SELF_DELAY:-5}'
pid=\$(pgrep -f 'packages/happy-cli/dist/index.mjs daemon start-sync' 2>/dev/null | head -1 || true)
bin=""
[ -n "\$pid" ] && bin=\$(ps -o args= -p "\$pid" | awk '{print \$1}')
case "\$bin" in /*) ;; *) bin=\$(command -v "\${bin:-node}" 2>/dev/null || echo "\$HOME/happy/.node/bin/node") ;; esac
exec "\$bin" --input-type=module - $cmd $* <<'HIVE_AGENT_EOF'
EOF
    cat "$HERE/hive-agent.mjs"
    echo 'HIVE_AGENT_EOF'
}

# The script is wrapped in one function that runs with stdin on /dev/null: bash -s
# reads its script from stdin as it goes, so anything in it that reads stdin
# (ssh, pnpm) would otherwise swallow the rest of the script.
wrap_main() { echo '__hive_main() {'; cat; echo; echo '}'; echo '__hive_main </dev/null'; }

on_host() { # on_host HOST  (stdin: a bash script)
    if is_hive "$1"; then
        wrap_main | /bin/bash -s
    else
        wrap_main | "${SSH[@]}" "$1" /bin/bash -s 2> >(grep -v -e 'post-quantum' -e 'store now, decrypt later' -e 'openssh.com/pq.html' >&2)
    fi
}

# --- commands ---------------------------------------------------------------------

cmd_snapshot() {
    resolve_snapshot
    say "hive daemon code: $HIVE_CODE"
    say "snapshot:         $SNAP_ID ($SNAP_NOTE)"
    say "tree now:         $TREE_ID (commit $SNAP_COMMIT, $SNAP_CHANGES changed paths, $SNAP_UNTRACKED untracked)"
    [ "$SNAP_CHANGES" = 0 ] || sed 's/^/  /' "$TMP/changes.txt"
}

cmd_status() {
    resolve_snapshot
    {
        agent_script "$HIVE_HOST" status | on_host "$HIVE_HOST" || echo "{\"node\":\"$HIVE_HOST\",\"error\":\"agent failed\"}"
        local n
        for n in $NODES; do
            is_hive "$n" && continue
            agent_script "$n" status | on_host "$n" || echo "{\"node\":\"$n\",\"error\":\"ssh or agent failed\"}"
        done
    } > "$TMP/status.jsonl"
    # Compare against the snapshot a rollout would install, stamped or not.
    HIVE_SNAPSHOT_ID="$SNAP_ID" HIVE_SNAPSHOT_NOTE="($SNAP_NOTE)" HIVE_PROTECT="$HIVE_PROTECT" \
        node "$HERE/hive-agent.mjs" render < "$TMP/status.jsonl"
}

node_apply_script() { # node_apply_script HOST
    local local_=0
    is_hive "$1" && local_=1
    cat <<EOF
export HIVE_ID='$SNAP_ID' HIVE_COMMIT='$SNAP_COMMIT' HIVE_PATCH_SHA='$SNAP_PATCH_SHA'
export HIVE_HOST='$HIVE_HOST' HIVE_REPO='$SNAP_REPO' HIVE_STORE='$HIVE_STORE'
export HIVE_DRY_RUN='$DRY_RUN' HIVE_SWITCH='$SWITCH' HIVE_LOCAL='$local_' HIVE_NODE_NAME='$1'
${HIVE_INSTALL_ARGS:+export HIVE_INSTALL_ARGS='$HIVE_INSTALL_ARGS'}
EOF
    cat "$HERE/node-apply.sh"
}

cmd_rollout() {
    resolve_snapshot
    say "== hive-rollout $([ "$DRY_RUN" = 1 ] && echo 'DRY RUN' || echo 'REAL') -> $NODES"
    say "snapshot $SNAP_ID: $SNAP_NOTE"
    say "  commit $SNAP_COMMIT, patch sha256 $SNAP_PATCH_SHA ($(wc -c < "$TMP/patch.diff" | tr -d ' ') bytes)"
    say "  tracked changes and untracked files in scope:"
    jq -r '.changes[]? // empty' "$TMP/manifest.json" | sed 's/^/    /'
    if [ "$DRY_RUN" != 1 ]; then
        [ "$SNAP_STAMPED" = 1 ] || [ "${HIVE_UNSTAMPED_OK:-0}" = 1 ] || die "refusing a real rollout of an unstamped tree; make hive-build CONFIRM=1 first, or HIVE_UNSTAMPED_OK=1"
        store_snapshot
    else
        say "  [would] store the snapshot in $HIVE_STORE/$SNAP_ID/ (patch.diff, manifest.json) for the nodes to fetch"
    fi
    local n rc=0
    for n in $NODES; do
        say ""
        say "-- $n"
        node_apply_script "$n" | on_host "$n" || { say "-- $n FAILED"; rc=1; }
    done
    say ""
    say "Daemons are not touched by a rollout. Next, each gated:"
    say "  make hive-repoint CONFIRM=1 NODES='$NODES'          # back up the unit/plist, point it at ~/happy-hive/current, restart the daemon"
    say "  make hive-relaunch-chats CONFIRM=1 NODES='$NODES'   # relaunch idle chats onto the new code"
    if [ "$CHATS" = 1 ]; then
        say ""
        say "CHATS=1: relaunch plan (read-only):"
        for n in $NODES; do agent_script "$n" relaunch | on_host "$n" || true; done
    fi
    return $rc
}

# Builds HIVE_SRC's tree on the hive the way a node builds it: into ~/happy-hive/<id>/
# (git archive of the commit + the snapshot patch, pnpm install --frozen-lockfile, tsc
# --noEmit, npx pkgroll, stamp, smoke test), then switches ~/happy-hive/current. The
# checkout's own dist, which the running daemon and its chats load, is never touched, so
# nothing ever sees a missing or half-written bundle; the daemon moves at hive-repoint.
cmd_build() {
    [ "$CONFIRM" = 1 ] && DRY_RUN=0   # the old spelling: make hive-build CONFIRM=1
    snapshot_tree "$HIVE_SRC"
    # In update-all, the build is the snapshot the run started with, which the later steps expect.
    [ -z "${BUILD_ID:-}" ] || [ "$BUILD_ID" = "$SNAP_ID" ] || die "$HIVE_SRC changed after update-all started ($BUILD_ID, now $SNAP_ID); run it again"
    say "== hive-build $([ "$DRY_RUN" = 1 ] && echo 'DRY RUN' || echo 'REAL'): $HIVE_SRC -> ~/happy-hive/$SNAP_ID on $HIVE_HOST"
    say "  commit $SNAP_COMMIT, patch sha256 $SNAP_PATCH_SHA ($(wc -c < "$TMP/patch.diff" | tr -d ' ') bytes), $SNAP_CHANGES changed paths in scope"
    if [ "$DRY_RUN" = 1 ]; then
        say "  [would] store the snapshot in $HIVE_STORE/$SNAP_ID/"
    else
        store_snapshot
    fi
    node_apply_script "$HIVE_HOST" | on_host "$HIVE_HOST"
}

cmd_repoint() {
    local n rc=0
    if [ "$CONFIRM" != 1 ]; then
        say "hive-repoint $([ "${HIVE_PLAN_OK:-0}" = 1 ] && echo 'DRY RUN' || echo 'refuses without CONFIRM=1 (it restarts each daemon)'). Plan for $NODES:"
    fi
    for n in $NODES; do
        {
            echo "export HIVE_CONFIRM='$CONFIRM' HIVE_NODE_NAME='$n' HIVE_EXPECT_ID='${HIVE_EXPECT_ID:-}'"
            if is_hive "$n"; then echo "export HIVE_REPOINT_BIN=1"; fi
            cat "$HERE/node-repoint.sh"
        } | on_host "$n" || rc=1
    done
    if [ "$CONFIRM" != 1 ]; then
        [ "${HIVE_PLAN_OK:-0}" = 1 ] && return $rc
        say "  make hive-repoint CONFIRM=1 NODES='$NODES'"; exit 2
    fi
    return $rc
}

cmd_relaunch() {
    local n rc=0 flag=""
    [ "$CONFIRM" = 1 ] && flag="--confirm"
    [ "${HIVE_RELAUNCH_ALL:-1}" = 1 ] && flag="$flag --all"
    [ -n "${HIVE_EXPECT_ID:-}" ] && flag="$flag --expect-id $HIVE_EXPECT_ID"
    [ "$SELF" = 1 ] || flag="$flag --no-self"
    if [ "$CONFIRM" != 1 ]; then
        say "hive-relaunch-chats $([ "${HIVE_PLAN_OK:-0}" = 1 ] && echo 'DRY RUN' || echo 'refuses without CONFIRM=1 (it SIGTERMs idle chats and resumes them)'). Plan for $NODES:"
    fi
    for n in $NODES; do
        agent_script "$n" relaunch $flag | on_host "$n" || rc=1
    done
    if [ "$CONFIRM" != 1 ]; then
        [ "${HIVE_PLAN_OK:-0}" = 1 ] && return $rc
        say "  make hive-relaunch-chats CONFIRM=1 NODES='$NODES'"; exit 2
    fi
    return $rc
}

# --- services: what each host runs from this repo besides the daemon --------------------
#
# node-services.sh on each host (the hive locally): the hive's browser stack containers run the
# checkout through bind mounts, so on the hive the snapshot is the checkout, which must still be
# the snapshot (HIVE_EXPECT_ID); a node's voice jobs move onto ~/happy-hive/<id>. Each restarts
# only if its code changed, then is checked healthy and on the new code.

# Do two snapshot ids hold the same code? Yes when their patches match and the commits between
# them change no path in HIVE_SCOPE (minus HIVE_EXCLUDE).
same_scope_code() {
    local a="$1" b="$2" ca cb p
    [ "${a#*-}" = "${b#*-}" ] || return 1
    ca="$(git -C "$HIVE_SRC" rev-parse -q --verify "${a%%-*}^{commit}" 2>/dev/null)" || return 1
    cb="$(git -C "$HIVE_SRC" rev-parse -q --verify "${b%%-*}^{commit}" 2>/dev/null)" || return 1
    local -a scope=() exclude=()
    set -f
    for p in $HIVE_SCOPE; do scope+=(":(glob)$p"); done
    for p in $HIVE_EXCLUDE; do exclude+=(":(exclude,glob)**/$p" ":(exclude,glob)**/$p/**"); done
    set +f
    git -C "$HIVE_SRC" diff --quiet "$ca" "$cb" -- "${scope[@]}" "${exclude[@]}"
}

# The hive first, then each node of NODES.
services_hosts() {
    local n hosts="$HIVE_HOST"
    for n in $NODES; do is_hive "$n" || hosts="$hosts $n"; done
    echo $hosts
}

# agent_vars: the Happy Agent build for node-services.sh (restart_agent, check_agent): VERSION,
# dist/bin on the hive (a node scp's its target from there: dist is not in the snapshot) and each
# target's sha256 (empty: not built), hashed once per hive.sh process.
AGENT_DIST="$HIVE_SRC/packages/happy-agent/packages/happy-agent/dist/bin"
agent_vars() {
    local t f v
    if [ ! -f "$TMP/agent.vars" ]; then
        v="$(tr -d '[:space:]' < "$SELFHOST_DIR/happy-agent/VERSION" 2>/dev/null || true)"
        {
            printf "export HIVE_AGENT_VERSION='%s' HIVE_AGENT_DIST='%s' HIVE_HIVE_HOST='%s' HIVE_AGENT_WAIT='%s' HIVE_AGENT_FINISH='%s'\n" \
                "$v" "$AGENT_DIST" "$HIVE_HOST" "${AGENT_WAIT:-120}" "${AGENT_FINISH:-7200}"
            for t in linux-x64 darwin-arm64; do
                f="$AGENT_DIST/happy-agent-$t"
                printf "export HIVE_AGENT_SHA_%s='%s'\n" "$(echo "$t" | tr 'a-z-' 'A-Z_')" "$([ -f "$f" ] && sha256sum "$f" | awk '{print $1}')"
            done
        } > "$TMP/agent.vars"
    fi
    cat "$TMP/agent.vars"
}

# services_script HOST MODE EXPECT: node-services.sh for HOST, with its variables and the
# registry (services.reg, comments dropped) in a quoted heredoc: no $(cat <<EOF), which bash
# 3.2 mis-parses.
services_script() {
    local n="$1" mode="$2" expect="$3"
    echo "export HIVE_CONFIRM='$CONFIRM' HIVE_NODE_NAME='$n' HIVE_EXPECT_ID='$expect' HIVE_SERVICES_MODE='$mode'"
    echo "export HIVE_ONLY='${HIVE_ONLY:-}' HIVE_FORCE='${FORCE:-0}' HIVE_RUN_START='${HIVE_RUN_START:-0}' HIVE_BROWSER_WAIT='${BROWSER_WAIT:-120}'"
    [ "$mode" = list ] || agent_vars
    if is_hive "$n"; then
        echo "export HIVE_ROLE=hive HIVE_SERVICES_SRC='$HIVE_SRC' HIVE_SELFHOST_DIR='$SELFHOST_DIR' HIVE_BROWSER_RESTART='$BROWSER_RESTART'"
    else
        echo "export HIVE_ROLE=node"
    fi
    echo "IFS= read -r -d '' HIVE_REGISTRY <<'HIVE_REG_EOF' || true"
    sed 's/#.*//; /^[[:space:]]*$/d' "$HERE/services.reg"
    echo "HIVE_REG_EOF"
    echo "export HIVE_REGISTRY"
    cat "$HERE/node-services.sh"
}

cmd_services() {
    local n rc=0 expect="${HIVE_EXPECT_ID:-}" tree
    [ -f "$HERE/services.reg" ] || die "$HERE/services.reg (the service registry) is missing"
    snapshot_tree "$HIVE_SRC"
    tree="$SNAP_ID"
    # Alone (make hive-services): the snapshot is what the hive's current holds, and the checkout must match it.
    [ -n "$expect" ] || expect="$(stamp_of "$HOME/happy-hive/current")"
    [ -n "$expect" ] || die "the hive's ~/happy-hive/current has no stamp: make hive-build CONFIRM=1 first"
    if [ "$CONFIRM" != 1 ]; then
        say "hive-services $([ "${HIVE_PLAN_OK:-0}" = 1 ] && echo 'DRY RUN' || echo 'refuses without CONFIRM=1 (it restarts services)'). Plan for the hive ($HIVE_HOST) and $NODES, snapshot $expect:"
    fi
    if [ "$tree" != "$expect" ] && same_scope_code "$expect" "$tree"; then
        # Commits that touch nothing the snapshot holds (another chat committing iOS work, say)
        # do not change what the services load.
        say "  note: $HIVE_SRC is now $tree; its commits since $expect change nothing in the snapshot's paths, so the services load the snapshot's code"
        tree="$expect"
    fi
    if [ "$tree" != "$expect" ]; then
        # The hive's services load the checkout itself: it must be the snapshot the nodes get.
        if [ "$CONFIRM" = 1 ]; then die "$HIVE_SRC is now $tree, not the snapshot $expect: the hive's services would load other code than the nodes; run make update-all again"; fi
        say "  note: $HIVE_SRC is now $tree, not $expect; a real run refuses until they match"
    fi
    local out="${HIVE_SERVICES_OUT:-$TMP/services.out}" nr
    for n in $(services_hosts); do
        services_script "$n" restart "$expect" | on_host "$n" | tee -a "$out" | sed '/^@@hive-/d' || { rc=1; break; }
    done
    nr="$(notready_list "$out")"
    if [ -n "$nr" ]; then
        say "  NOT READY so far ($(printf '%s\n' "$nr" | grep -c .); update-all retries them at the end):"
        printf '%s\n' "$nr" | awk -F'\t' '{ printf "    %-9s %-24s %s\n", $1, $2, $3 }'
    fi
    if [ "$CONFIRM" != 1 ]; then
        [ "${HIVE_PLAN_OK:-0}" = 1 ] && return $rc
        say "  make hive-services CONFIRM=1 NODES='$NODES'"; exit 2
    fi
    return $rc
}

# --- readiness: the table (make hive-ready, and update-all's last step) ---------------------

# print_upfront: what update-all will touch, from the registry, per host (node-services.sh list).
print_upfront() {
    local n f="$TMP/upfront"
    say ""
    say "== update-all will touch (services.reg):"
    say "   steps: hive-build, agent-build ($(agent_build_state)), hive-repoint ($HIVE_HOST), hive-server, rollout ($NODES), repoint ($NODES),"
    say "          services, relaunch (every idle chat on $HIVE_HOST $NODES), retry (pieces left busy), ready (the readiness table)"
    for n in $(services_hosts); do
        : > "$f"
        if ! services_script "$n" list "${BUILD_ID:-}" | on_host "$n" > "$f" 2>&1; then
            say "   $n: could not list its services ($(grep -v '^@@' "$f" | tail -1))"; continue
        fi
        say "   $n:"
        awk -F'\t' '/^@@hive-list\t/ {
            how = $5 ~ /^step:/ ? "the " substr($5, 6) " step" : $5 == "report" ? "reported only (not ours)" : "restart_" $5
            printf "     %-22s %-28s %s\n", $3, how, $6 }' "$f" | while IFS= read -r l; do say "$l"; done
    done
}

# notready_list FILE...: "host<TAB>piece<TAB>why", one per piece (the last word wins).
notready_list() { cat "$@" 2>/dev/null | awk -F'\t' '/^@@hive-notready\t/ { k = $2 "\t" $3; if (!(k in w)) o[++n] = k; w[k] = $4 } END { for (i = 1; i <= n; i++) print o[i] "\t" w[o[i]] }'; }

# cmd_ready: every host's check rows, a table, the NOT READY list and the verdict.
# HIVE_NOTREADY_FILES: the update-all run's @@hive-notready lines (what stayed busy), merged in.
cmd_ready() {
    local n expect="${BUILD_ID:-$(stamp_of "$HOME/happy-hive/current")}" f="$TMP/ready.out" nr="$TMP/notready" bad
    [ -f "$HERE/services.reg" ] || die "$HERE/services.reg (the service registry) is missing"
    : > "$f"
    for n in $(services_hosts); do
        if ! services_script "$n" check "$expect" | on_host "$n" > "$TMP/ready.$n" 2>&1; then
            printf '@@hive-ready\t%s\t(check)\t-\t-\t-\tNOT READY\t%s\n' "$n" "the check failed: $(grep -v '^@@' "$TMP/ready.$n" | tail -1 | cut -c1-160)" >> "$TMP/ready.$n"
        fi
        grep '^@@hive-ready' "$TMP/ready.$n" >> "$f" || true
    done
    # shellcheck disable=SC2086
    notready_list ${HIVE_NOTREADY_FILES:-} > "$nr"
    say "== readiness, snapshot ${expect:-?}$([ "${HIVE_RUN_START:-0}" != 0 ] && echo ", restarted since $(date -d "@$HIVE_RUN_START" +%H:%M:%S)") ($(date +%H:%M:%S))"
    awk -F'\t' 'BEGIN { printf "%-9s %-24s %-10s %-26s %-19s %s\n", "HOST", "SERVICE", "STATUS", "CODE", "STARTED", "HEALTH / NOTE" }
        { code = length($4) > 26 ? substr($4, 1, 25) "~" : $4
          printf "%-9s %-24s %-10s %-26s %-19s %s%s\n", $2, $3, $7, code, $5, $6, ($8 != "" ? "  | " $8 : "") }' "$f" | while IFS= read -r l; do say "$l"; done
    bad="$(awk -F'\t' '$7 == "NOT READY" { printf "%s\t%s\t%s\n", $2, $3, $8 }' "$f")"
    if [ -s "$nr" ]; then bad="$(printf '%s\n%s' "$bad" "$(cat "$nr")" | awk -F'\t' 'NF && !s[$1 "\t" $2]++')"; fi
    say ""
    if [ -z "$bad" ]; then
        say "== READY: every service on every host is up, healthy and on the snapshot"
        return 0
    fi
    say "== NOT READY ($(printf '%s\n' "$bad" | grep -c .)):"
    printf '%s\n' "$bad" | awk -F'\t' 'NF { printf "   %-9s %-24s %s\n", $1, $2, $3 }' | while IFS= read -r l; do say "$l"; done
    return 1
}

# --- the hive's server ----------------------------------------------------------------
#
# The selfhost server on the hive is the Rust server: compose service happy-server-rs of
# project happy-selfhost (selfhost/docker-compose.yml, profile rs), image
# happy-selfhost/happy-server-rs:latest, built with Dockerfile.server from the snapshot's
# build dir ~/happy-hive/<id> (HAPPY_SERVER_RS_CONTEXT; the checkout's working tree is never
# the context, so the server runs exactly the snapshot every node gets). make server-rs-recreate
# then always recreates the container (--force-recreate; one instance per database: the old one
# stops first), and the check is: healthy, GET /health, and the running container's image is the
# image just built. What it was built from is recorded in ~/happy-hive/services/happy-server-rs.json.
# Nothing here reads or prints .env.

server_container() {
    docker ps -a --filter label=com.docker.compose.project=happy-selfhost \
        --filter label=com.docker.compose.service=happy-server-rs --format '{{.ID}}' | head -1
}

server_health() { docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{end}}' "$1" 2>/dev/null || true; }

server_show() {
    local c img
    c="$(server_container)"
    img="$(docker image inspect -f '{{.Id}} built {{.Created}}' happy-selfhost/happy-server-rs:latest 2>/dev/null | sed -E 's#sha256:([0-9a-f]{12})[0-9a-f]*#\1#; s#(built [0-9T:-]{19})[^ ]*#\1#' || true)"
    say "  image   happy-selfhost/happy-server-rs:latest ${img:-missing}"
    if [ -n "$c" ]; then
        say "  running $(docker inspect -f '{{.Name}} image {{.Image}} started {{.State.StartedAt}} {{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{end}}' "$c" | sed -E 's#sha256:([0-9a-f]{12})[0-9a-f]*#\1#; s#^/##; s#(started [0-9T:-]{19})[^ ]*#\1#')"
    else
        say "  running (no happy-server-rs container)"
    fi
    say "  health  GET http://127.0.0.1:3005/health -> $(curl -fsS --max-time 5 http://127.0.0.1:3005/health 2>/dev/null | head -c 200 || echo unreachable)"
}

server_reconnects() { # every host's daemon is back on the server
    local h rc=0
    for h in $HIVE_HOST $NODES; do
        agent_script "$h" online --timeout "${HIVE_RECONNECT_WAIT:-120}" | on_host "$h" || rc=1
    done
    return $rc
}

cmd_server() {
    local id ctx built run c i rec="$HOME/happy-hive/services"
    # In update-all, the snapshot just built; alone (make hive-server), the hive's current.
    id="${BUILD_ID:-$(stamp_of "$HOME/happy-hive/current")}"
    [ -n "$id" ] || die "no snapshot: ~/happy-hive/current has no stamp (make hive-build CONFIRM=1 first)"
    ctx="$HOME/happy-hive/$id"
    say "== hive-server $([ "$DRY_RUN" = 1 ] && echo 'DRY RUN' || echo 'REAL'): happy-server-rs from the snapshot $id ($ctx)"
    server_show
    if [ "$DRY_RUN" = 1 ]; then
        [ -f "$ctx/.hive/done" ] || say "  note: $ctx is not built yet (the hive-build step builds it first)"
        say "  [would] HAPPY_SERVER_RS_CONTEXT=$ctx make -C $SELFHOST_DIR server-rs-build   # the image from the snapshot tree; the running server is untouched"
        say "  [would] make -C $SELFHOST_DIR server-rs-recreate   # compose up --force-recreate --wait happy-server-rs: always a new container"
        say "  [would] check: container healthy, GET /health ok, its image is the one just built, and the daemons on $HIVE_HOST $NODES back on the server"
        return 0
    fi
    [ -f "$ctx/.hive/done" ] || die "$ctx is not a finished hive build"
    [ -f "$ctx/Dockerfile.server" ] && [ -d "$ctx/packages/happy-server-rs" ] || die "$ctx lacks Dockerfile.server or packages/happy-server-rs"
    HAPPY_SERVER_RS_CONTEXT="$ctx" make -C "$SELFHOST_DIR" --no-print-directory server-rs-build
    built="$(docker image inspect -f '{{.Id}}' happy-selfhost/happy-server-rs:latest)"
    say "  built image ${built:7:12} from $ctx"
    HAPPY_SERVER_RS_CONTEXT="$ctx" make -C "$SELFHOST_DIR" --no-print-directory server-rs-recreate
    c="$(server_container)"
    [ -n "$c" ] || die "no happy-server-rs container after make server-rs-recreate"
    for i in $(seq 1 36); do
        [ "$(server_health "$c")" = healthy ] && break
        sleep 5
    done
    server_show
    [ "$(server_health "$c")" = healthy ] || die "happy-server-rs is not healthy"
    curl -fsS --max-time 5 -o /dev/null http://127.0.0.1:3005/health || die "GET /health failed"
    run="$(docker inspect -f '{{.Image}}' "$c")"
    [ "$run" = "$built" ] || die "the running container has image ${run:7:12}, not the image just built (${built:7:12})"
    mkdir -p "$rec"
    printf '{"service":"happy-server-rs","snapshot":"%s","image":"%s","context":"%s","at":"%s"}\n' \
        "$id" "$built" "$ctx" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$rec/happy-server-rs.json.tmp"
    mv "$rec/happy-server-rs.json.tmp" "$rec/happy-server-rs.json"
    say "  happy-server-rs recreated on image ${built:7:12} (snapshot $id), healthy, GET /health ok"
    server_reconnects || die "a daemon did not reconnect to the server"
}

# --- update-all: everything, as one detached job ------------------------------------------

# The chats in this process's ancestry: the session that ran make, if any.
caller_chats() {
    local pid=$$ ppid args out="" i
    for i in $(seq 1 64); do
        ppid="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ' || true)"
        [ -n "$ppid" ] && [ "$ppid" -gt 1 ] || break
        args="$(ps -o args= -p "$ppid" 2>/dev/null || true)"
        if [[ "$args" =~ /packages/happy-cli/dist/index\.mjs\  ]] && ! [[ "$args" =~ index\.mjs\ daemon\  ]]; then out="$out $ppid"; fi
        pid="$ppid"
    done
    echo $out
}

json_str() { node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$1"; }

write_state() { # write_state STEP [STATUS]
    local f="$UPDATE_DIR/state.json"
    printf '{"runId":%s,"pid":%s,"log":%s,"dryRun":%s,"nodes":%s,"step":%s,"status":%s,"updatedAt":%s}\n' \
        "$(json_str "$RUN_ID")" "${STATE_PID:-$$}" "$(json_str "$RUN_LOG")" "$([ "$DRY_RUN" = 1 ] && echo true || echo false)" \
        "$(json_str "$NODES")" "$(json_str "$1")" "$(json_str "${2:-running}")" "$(json_str "$(date -u +%Y-%m-%dT%H:%M:%SZ)")" > "$f.tmp.$$"
    mv "$f.tmp.$$" "$f"
}

STEPS_DONE=()
run_step() { # run_step NAME COMMAND...   (in a subshell; update-all stops at the first failure)
    local name="$1" rc
    shift
    write_state "$name"
    say ""
    say "=== $(date +%H:%M:%S) step $name$([ "$DRY_RUN" = 1 ] && echo ' (dry run)')"
    # A fresh process, not a subshell: run_step is called from an || list, where bash
    # ignores set -e in every function and subshell under it, so a failing command in a
    # step would not stop the step. hive.sh step runs it with set -e in force.
    set +e; "$HIVE_SH" step "$@"; rc=$?; set -e
    if [ "$rc" -ne 0 ]; then
        FAILED_STEP="$name"
        say "=== step $name FAILED (exit $rc); update-all stops here"
        return "$rc"
    fi
    STEPS_DONE+=("$name")
}

# Each step with the variables it needs; the plan variants change nothing.
step_hive_repoint() { NODES="$HIVE_HOST" CONFIRM="$U_CONFIRM" HIVE_PLAN_OK="$U_PLAN" HIVE_EXPECT_ID="$BUILD_ID" cmd_repoint; }
step_rollout()      { HIVE_SNAPSHOT_ID="$BUILD_ID" cmd_rollout; }
step_repoint()      { CONFIRM="$U_CONFIRM" HIVE_PLAN_OK="$U_PLAN" HIVE_EXPECT_ID="$BUILD_ID" cmd_repoint; }
step_services()     { CONFIRM="$U_CONFIRM" HIVE_PLAN_OK="$U_PLAN" HIVE_EXPECT_ID="$BUILD_ID" HIVE_SERVICES_OUT="$UPDATE_DIR/runs/$RUN_ID.services.out" cmd_services; }
# agent-build: the Happy Agent from this repo (make agent-build-all, from agent.mk), once that target exists.
agent_build_state() {
    if make -s -C "$SELFHOST_DIR" --no-print-directory -n agent-build-all >/dev/null 2>&1; then echo "make agent-build-all"
    else echo "pending: agent.mk not included yet"; fi
}
step_agent_build() {
    local st
    st="$(agent_build_state)"
    case "$st" in pending*) say "agent-build: $st (no make agent-build-all target); nothing to build"; return 0 ;; esac
    if [ "$DRY_RUN" = 1 ]; then say "[would] make -C $SELFHOST_DIR agent-build-all"; return 0; fi
    env -u DRY_RUN -u CONFIRM make -C "$SELFHOST_DIR" --no-print-directory agent-build-all < /dev/null
}
# retry: every piece the services step left NOT READY (busy, blocked), once more, per host, with
# HIVE_ONLY set to them; what is still NOT READY after it ends up in the readiness verdict.
step_retry() {
    local f="$UPDATE_DIR/runs/$RUN_ID.services.out" out="$UPDATE_DIR/runs/$RUN_ID.retry.out" h only rc=0
    : > "$out"
    notready_list "$f" > "$TMP/nr"
    if [ ! -s "$TMP/nr" ]; then say "the services step left nothing NOT READY: nothing to retry"; return 0; fi
    for h in $(cut -f1 "$TMP/nr" | awk '!s[$0]++'); do
        only="$(awk -F'\t' -v h="$h" '$1 == h { print $2 }' "$TMP/nr" | awk '!s[$0]++' | tr '\n' ' ' | sed 's/ *$//')"
        if [ "$DRY_RUN" = 1 ]; then
            say "[would] $h: retry $only (HIVE_ONLY), each with its bounded idle wait$([ "${FORCE:-0}" = 1 ] && echo '; FORCE=1: without waiting')"
            awk -F'\t' -v h="$h" '$1 == h { printf "@@hive-notready\t%s\t%s\t%s\n", $1, $2, $3 }' "$TMP/nr" >> "$out"
            continue
        fi
        say "$h: retrying $only"
        HIVE_ONLY="$only" CONFIRM="$U_CONFIRM" HIVE_EXPECT_ID="$BUILD_ID" services_script "$h" restart "$BUILD_ID" \
            | on_host "$h" | tee -a "$out" | sed '/^@@hive-/d' || rc=1
    done
    return $rc
}
# ready: the readiness table and the verdict (READY / NOT READY), with what the retry left busy.
step_ready() {
    local rc=0 v="$UPDATE_DIR/runs/$RUN_ID.verdict"
    HIVE_NOTREADY_FILES="$UPDATE_DIR/runs/$RUN_ID.retry.out" cmd_ready | tee "$UPDATE_DIR/runs/$RUN_ID.ready.txt" || rc=$?
    if [ "$rc" = 0 ]; then echo READY > "$v"; else echo "NOT READY" > "$v"; fi
    [ "$DRY_RUN" != 1 ] || say "(dry run: this is the state now, before anything was restarted; a real run must end READY)"
    return 0
}
# The relaunch output carries machine-readable @@hive-* lines for the summary; the log gets the rest.
step_relaunch() {
    NODES="$HIVE_HOST $NODES" CONFIRM="$U_CONFIRM" HIVE_PLAN_OK="$U_PLAN" HIVE_EXPECT_ID="$BUILD_ID" cmd_relaunch \
        | tee -a "$UPDATE_DIR/runs/$RUN_ID.relaunch.out" | sed '/^@@hive-/d'
}
step_status() {
    cmd_status | tee "$UPDATE_DIR/runs/$RUN_ID.status.txt"
    cp "$TMP/status.jsonl" "$UPDATE_DIR/runs/$RUN_ID.status.jsonl"
}

write_summary() { # write_summary EXIT_CODE
    local f="$UPDATE_DIR/runs/$RUN_ID.json"
    RC="$1" RUN_ID="$RUN_ID" RUN_LOG="$RUN_LOG" DRY="$DRY_RUN" FAILED="${FAILED_STEP:-}" BUILD_ID="${BUILD_ID:-}" \
    STEPS="${STEPS_DONE[*]:-}" HOSTS="$HIVE_HOST $NODES" SELF_ON="$SELF" SELF_LOG="$SELF_LOG" SELF_PIDS="${HIVE_SELF_PIDS:-}" \
    STATUS_JSONL="$UPDATE_DIR/runs/$RUN_ID.status.jsonl" RELAUNCH_OUT="$UPDATE_DIR/runs/$RUN_ID.relaunch.out" \
    STEPS_RC="${steps_rc:-$1}" VERDICT_FILE="$UPDATE_DIR/runs/$RUN_ID.verdict" READY_TXT="$UPDATE_DIR/runs/$RUN_ID.ready.txt" node -e '
        const fs = require("fs"), e = process.env;
        const tagged = (f, tag) => { try { return fs.readFileSync(f, "utf8").split("\n").filter((l) => l.startsWith(tag)).map((l) => JSON.parse(l.slice(tag.length))); } catch { return []; } };
        let nodes = [];
        try {
            nodes = fs.readFileSync(e.STATUS_JSONL, "utf8").split("\n").filter(Boolean).map((l) => JSON.parse(l)).map((r) => r.error
                ? { node: r.node, error: r.error }
                : { node: r.node, daemonPid: r.daemon?.pid ?? null, snapshot: r.daemon ? (r.daemon.id || "unstamped") : null,
                    current: r.hiveCurrent?.id ?? null, online: r.machine ? !!r.machine.active : null, chats: r.chats.length });
        } catch {}
        const results = tagged(e.RELAUNCH_OUT, "@@hive-result ");
        const pick = (actions) => results.filter((r) => actions.includes(r.action)).map(({ node, pid, sessionId, path, reason }) => ({ node, pid, sessionId, path, reason: reason || undefined }));
        // The calling chats: the relaunch step tags them (with their sessions); when it did not
        // run (an earlier step failed), the pids found at launch still name them.
        let self = tagged(e.RELAUNCH_OUT, "@@hive-self ");
        if (!self.length && (e.SELF_PIDS || "").trim()) self = [{ pids: e.SELF_PIDS.trim().split(/\s+/).map(Number), sessions: [] }];
        const ok = e.RC === "0", stepsOk = e.STEPS_RC === "0";
        let verdict = null, notReady = [];
        try { verdict = fs.readFileSync(e.VERDICT_FILE, "utf8").trim(); } catch {}
        try {
            const t = fs.readFileSync(e.READY_TXT, "utf8").split("\n"), i = t.findIndex((l) => l.startsWith("== NOT READY"));
            if (i >= 0) notReady = t.slice(i + 1).filter((l) => /^ {3}\S/.test(l)).map((l) => { const m = l.trim().match(/^(\S+)\s+(\S+)\s*(.*)$/); return m ? { host: m[1], piece: m[2], why: m[3] } : { why: l.trim() }; });
        } catch {}
        const out = {
            runId: e.RUN_ID, ok, exitCode: Number(e.RC), failedStep: e.FAILED || null, dryRun: e.DRY === "1",
            snapshot: e.BUILD_ID || null, steps: e.STEPS ? e.STEPS.split(" ") : [], hosts: e.HOSTS.split(" "), log: e.RUN_LOG,
            readiness: verdict, notReady,
            nodes,
            chats: { relaunched: pick(["relaunched"]), wouldRelaunch: pick(["would-relaunch"]), skipped: pick(["skipped"]), failed: pick(["failed"]) },
            self: e.SELF_ON !== "1" ? { skipped: "SELF=0" } : {
                pids: self.flatMap((s) => s.pids), sessions: self.flatMap((s) => s.sessions),
                plan: !self.length ? "no calling chat" : !stepsOk ? "not relaunched: update-all failed"
                    : e.DRY === "1" ? "dry run: would be relaunched last by a detached helper" : "handed to the detached helper, last",
                helperLog: self.length && stepsOk && e.DRY !== "1" ? e.SELF_LOG : null },
            finishedAt: new Date().toISOString(),
        };
        process.stdout.write(JSON.stringify(out, null, 2) + "\n");' > "$f.tmp"
    mv "$f.tmp" "$f"
    # last.json points at the newest run; every run's file is kept in runs/.
    ln -sfn "runs/$RUN_ID.json" "$UPDATE_DIR/last.json"
}

# The calling chats, last: a helper in its own session (setsid) and process group, so it
# outlives this job and the chat it relaunches. It does not inherit the update lock.
step_self() {
    local pids="${HIVE_SELF_PIDS:-}" f
    [ "$SELF" = 1 ] || { say "SELF=0: the calling chat${pids:+ (pid $pids)} is not relaunched"; return 0; }
    [ -n "$pids" ] || { say "no calling chat in this run's ancestry: nothing to relaunch last"; return 0; }
    if [ "$DRY_RUN" = 1 ]; then
        agent_script "$HIVE_HOST" relaunch-self --pids "${pids// /,}" | on_host "$HIVE_HOST" | sed '/^@@hive-/d'
        say "[would] start the detached helper: setsid nohup /bin/bash $UPDATE_DIR/runs/$RUN_ID.self.sh > $SELF_LOG"
        return 0
    fi
    f="$UPDATE_DIR/runs/$RUN_ID.self.sh"
    agent_script "$HIVE_HOST" relaunch-self --pids "${pids// /,}" --confirm | wrap_main > "$f"
    setsid nohup /bin/bash "$f" > "$SELF_LOG" 2>&1 < /dev/null 9>&- &
    say "started the detached helper (pid $!) for the calling chat(s) $pids: it waits for the turn to end, then SIGTERMs and resumes them"
    say "  its log: $SELF_LOG"
}

summary_line() {
    jq -r '"ok \(.ok), exit \(.exitCode)\(if .failedStep then ", failed at \(.failedStep)" else "" end); \(.readiness // "no readiness verdict")\(if (.notReady // []) | length > 0 then " (\(.notReady | length))" else "" end); chats relaunched \(.chats.relaunched|length), would relaunch \(.chats.wouldRelaunch|length), left running \(.chats.skipped|length), failed \(.chats.failed|length); self: \(.self.plan // .self.skipped)"' "$1"
}

# The job body, run by update (detached) or inline with FOREGROUND=1. Holds the lock on fd 9.
#   1 hive-build    the source tree into ~/happy-hive/<id> on the hive, stamped; current switched
#   2 hive-repoint  the hive's daemon onto ~/happy-hive/current (and ~/.local/bin/happy); restart, verify stamp
#   3 hive-server   make server-rs-build from ~/happy-hive/<id> + server-rs-recreate; healthy, /health,
#                   the running image is the one built, every daemon reconnected
#   4 rollout       the same snapshot onto NODES
#   5 repoint       NODES' daemons onto it
#   6 services      the services each host runs from this repo (the hive's browser stack, a Mac's
#                   voice jobs) restarted onto the snapshot where their code changed; healthy, on it
#   1b agent-build  make agent-build-all (the Happy Agent from this repo, agent.mk), once that target exists
#   7 relaunch      every idle chat on the hive and NODES (HIVE_RELAUNCH_ALL=1, the default); a busy,
#                   keyless or calling chat is left running
#   8 status        the daemons and chats per host
#   9 retry         every piece the services step left NOT READY (busy past its wait, blocked), once
#                   more on its host (HIVE_ONLY); never forced unless FORCE=1
#  10 ready         the readiness table (make hive-ready) and the verdict: READY, or NOT READY with
#                   (host, piece, why); a real run that ends NOT READY exits 3. Then the summary
#                   (last.json); then, last, the calling chat.
# First, the up-front list of every step and every service per host (services.reg).
cmd_update_job() {
    RUN_ID="${HIVE_RUN_ID:?}"
    RUN_LOG="${HIVE_RUN_LOG:?}"
    SELF_LOG="$LOG_DIR/hive-relaunch-$RUN_ID.log"
    FAILED_STEP=""
    U_PLAN=0; U_CONFIRM=1
    [ "$DRY_RUN" = 1 ] && { U_PLAN=1; U_CONFIRM=0; }
    local rc=0 mode
    mode="$([ "$DRY_RUN" = 1 ] && echo 'DRY RUN' || echo 'REAL')"
    say "== update-all $mode, run $RUN_ID, pid $$, $(date)"
    say "   hosts: $HIVE_HOST (the hive) $NODES; source $HIVE_SRC; SELF=$SELF; calling chat(s) on $HIVE_HOST: $([ "$SELF" = 1 ] && echo "${HIVE_SELF_PIDS:-none}" || echo "not relaunched (SELF=0)")${HIVE_PROTECT:+; HIVE_PROTECT=$HIVE_PROTECT}"
    write_state start
    snapshot_tree "$HIVE_SRC"
    BUILD_ID="$SNAP_ID"
    say "   snapshot $BUILD_ID (commit ${SNAP_COMMIT:0:12}, $SNAP_CHANGES changed paths in scope)"
    : > "$UPDATE_DIR/runs/$RUN_ID.relaunch.out"
    : > "$UPDATE_DIR/runs/$RUN_ID.services.out"
    : > "$UPDATE_DIR/runs/$RUN_ID.retry.out"
    rm -f "$UPDATE_DIR/runs/$RUN_ID.verdict"
    # A real run: every restarted service must have started after this (the readiness check).
    HIVE_RUN_START=0
    [ "$DRY_RUN" = 1 ] || HIVE_RUN_START="$(date +%s)"
    export RUN_ID RUN_LOG SELF_LOG BUILD_ID U_PLAN U_CONFIRM HIVE_RUN_START
    print_upfront
    {
        run_step hive-build cmd_build &&
        run_step agent-build step_agent_build &&
        run_step hive-repoint step_hive_repoint &&
        run_step hive-server cmd_server &&
        run_step rollout step_rollout &&
        run_step repoint step_repoint &&
        run_step services step_services &&
        run_step relaunch step_relaunch &&
        run_step status step_status &&
        run_step retry step_retry &&
        run_step ready step_ready
    } || rc=$?
    local steps_rc="$rc" verdict
    verdict="$(cat "$UPDATE_DIR/runs/$RUN_ID.verdict" 2>/dev/null || echo "NOT READY")"
    [ "$rc" != 0 ] || [ "$verdict" = READY ] || [ "$DRY_RUN" = 1 ] || rc=3
    write_state "${FAILED_STEP:-done}" "$([ "$rc" = 0 ] && echo finished || { [ "$rc" = 3 ] && echo "not ready" || echo failed; })"
    write_summary "$rc"
    say ""
    say "=== summary ($UPDATE_DIR/last.json -> runs/$RUN_ID.json): $(summary_line "$UPDATE_DIR/last.json")"
    if [ "$steps_rc" = 0 ]; then
        say ""
        say "=== $(date +%H:%M:%S) last step: the calling chat$([ "$DRY_RUN" = 1 ] && echo ' (dry run)')"
        step_self || say "the self-relaunch helper could not be started"
    fi
    if [ "$steps_rc" != 0 ]; then say "== update-all $mode FAILED at ${FAILED_STEP:-?}: NOT READY, $(date)"
    elif [ "$DRY_RUN" = 1 ]; then say "== update-all DRY RUN finished, $(date); the readiness above is today's state (a real run must end READY)"
    else say "== update-all REAL finished: $verdict, $(date)"; fi
    return "$rc"
}

# make update-all: take the lock, start the job detached (or inline with FOREGROUND=1), return.
cmd_update_launch() {
    mkdir -p "$UPDATE_DIR/runs" "$LOG_DIR"
    exec 9>>"$UPDATE_DIR/lock"
    if ! flock -n 9; then
        say "update-all is already running: $(jq -r '"run \(.runId), pid \(.pid), step \(.step)"' "$UPDATE_DIR/state.json" 2>/dev/null || echo '?')"
        say "  make -C $SELFHOST_DIR update-all-status    # or update-all-wait"
        exit 1
    fi
    local run log self=""
    run="$(date +%Y%m%d_%H%M%S)"
    log="$LOG_DIR/hive-update-$run.log"
    [ "$SELF" = 1 ] && self="$(caller_chats)"
    : > "$log"
    ln -sfn "$(basename "$log")" "$LOG_DIR/hive-update-current"
    # The job runs a private copy of these scripts: bash reads a script as it runs, so an edit
    # to the checkout's hive.sh mid-run would otherwise break the running job.
    local code="$UPDATE_DIR/runs/$run.code"
    mkdir -p "$code"
    cp "$HERE/hive.sh" "$HERE/hive-agent.mjs" "$HERE/node-apply.sh" "$HERE/node-repoint.sh" "$HERE/node-services.sh" "$HERE/services.reg" "$code/"
    export HIVE_RUN_ID="$run" HIVE_RUN_LOG="$log" HIVE_SELF_PIDS="$self" NODES DRY_RUN SELF HIVE_PROTECT HIVE_SRC BROWSER_RESTART
    export HIVE_SELFHOST_DIR="$SELFHOST_DIR"
    if [ "$FOREGROUND" = 1 ]; then
        say "update-all$([ "$DRY_RUN" = 1 ] && echo ' DRY RUN') in the FOREGROUND (FOREGROUND=1), log $log"
        set +e
        "$code/hive.sh" update-job 2>&1 | tee "$log"
        exit "${PIPESTATUS[0]}"
    fi
    # Its own session and process group: it survives the calling chat, the hive daemon and the server restarting.
    setsid nohup "$code/hive.sh" update-job > "$log" 2>&1 < /dev/null &
    local pid=$!
    # The state is the new run's from here on, so a refusal or a status never shows the last one.
    RUN_ID="$run" RUN_LOG="$log" STATE_PID="$pid" write_state start
    say "update-all$([ "$DRY_RUN" = 1 ] && echo ' DRY RUN') started in the background: pid $pid"
    say "  log:    $log  (newest: $LOG_DIR/hive-update-current)"
    say "  result: $UPDATE_DIR/last.json when it ends"
    say "  watch:  make -C $SELFHOST_DIR update-all-status   |   make -C $SELFHOST_DIR update-all-wait"
}

cmd_update_status() {
    local st="$UPDATE_DIR/state.json" running=0 run log step status dry
    [ -f "$st" ] || { say "update-all has never run here ($st missing)"; return 0; }
    if [ -f "$UPDATE_DIR/lock" ] && ! flock -n "$UPDATE_DIR/lock" true; then running=1; fi
    run="$(jq -r .runId "$st")"; log="$(jq -r .log "$st")"; step="$(jq -r .step "$st")"; status="$(jq -r .status "$st")"
    dry="$(jq -r 'if .dryRun then " (dry run)" else "" end' "$st")"
    if [ "$running" = 1 ]; then
        say "update-all RUNNING: run $run$dry, pid $(jq -r .pid "$st"), step $step (since $(jq -r .updatedAt "$st"))"
        say "log $log:"
        tail -n "${TAIL_LINES:-25}" "$log" | sed 's/^/  /'
        return 0
    fi
    say "update-all not running. Last run $run$dry: $status (step $step)"
    say "log $log"
    if [ -f "$UPDATE_DIR/runs/$run.json" ]; then
        jq -r '"ok \(.ok), exit \(.exitCode)\(if .failedStep then ", failed at \(.failedStep)" else "" end), snapshot \(.snapshot), finished \(.finishedAt)",
            "readiness: \(.readiness // "none")\(if (.notReady // []) | length > 0 then "; NOT READY: " + (.notReady | map("\(.host) \(.piece)") | join(", ")) else "" end)",
            "chats: relaunched \(.chats.relaunched|length), would relaunch \(.chats.wouldRelaunch|length), left running \(.chats.skipped|length), failed \(.chats.failed|length)",
            (.chats.relaunched[] | "  relaunched      \(.node) pid \(.pid) \(.sessionId) \(.path // "")"),
            (.chats.wouldRelaunch[] | "  would relaunch  \(.node) pid \(.pid) \(.sessionId) \(.path // "")"),
            (.chats.failed[] | "  FAILED          \(.node) pid \(.pid) \(.sessionId): \(.reason)"),
            (.chats.skipped[] | "  left running    \(.node) pid \(.pid) \(.sessionId // "-"): \(.reason)"),
            "self: \(.self.plan // .self.skipped)\(if (.self.pids // []) | length > 0 then " pid \(.self.pids | map(tostring) | join(","))" else "" end)\(if .self.helperLog then " (helper log \(.self.helperLog))" else "" end)"' "$UPDATE_DIR/runs/$run.json"
    else
        say "no result file for run $run; the end of its log:"
        tail -n 25 "$log" | sed 's/^/  /'
    fi
    if [ -f "$UPDATE_DIR/runs/$run.status.txt" ]; then
        say ""
        cat "$UPDATE_DIR/runs/$run.status.txt"
    fi
    local sl="$LOG_DIR/hive-relaunch-$run.log"
    if [ -f "$sl" ]; then say ""; say "self-relaunch helper ($sl):"; tail -n 10 "$sl" | sed 's/^/  /'; fi
}

cmd_update_wait() {
    local st="$UPDATE_DIR/state.json" run
    [ -f "$st" ] || die "update-all has never run here"
    say "waiting for update-all run $(jq -r .runId "$st") (pid $(jq -r .pid "$st")) ..."
    flock "$UPDATE_DIR/lock" true
    run="$(jq -r .runId "$st")"
    cmd_update_status
    [ -f "$UPDATE_DIR/runs/$run.json" ] || die "run $run left no result file"
    exit "$(jq -r .exitCode "$UPDATE_DIR/runs/$run.json")"
}

case "${1:-}" in
    status) cmd_status ;;
    snapshot) cmd_snapshot ;;
    build) cmd_build ;;
    rollout) cmd_rollout ;;
    repoint) cmd_repoint ;;
    relaunch) cmd_relaunch ;;
    server) cmd_server ;;
    services) cmd_services ;;
    update) cmd_update_launch ;;
    update-job) cmd_update_job ;;
    ready) cmd_ready ;;
    update-status) cmd_update_status ;;
    update-wait) cmd_update_wait ;;
    step) # one update-all step in its own process (see run_step)
        case "${2:-}" in
            cmd_build|step_agent_build|cmd_server|step_hive_repoint|step_rollout|step_repoint|step_services|step_relaunch|step_status|step_retry|step_ready) "$2" ;;
            *) die "unknown step ${2:-}" ;;
        esac ;;
    *) die "usage: hive.sh status|snapshot|build|rollout|repoint|relaunch|server|services|ready|update|update-status|update-wait" ;;
esac
