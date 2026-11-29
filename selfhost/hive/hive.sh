#!/usr/bin/env bash
# hive.sh: install the code the hive's daemon runs on every node (addons).
# Driven by selfhost/hive.mk; see the targets there. Runs on the hive (prep-ml).
#
#   hive.sh status
#   hive.sh snapshot                      print the snapshot of the hive daemon's tree
#   hive.sh build      CONFIRM=1          build the hive daemon's checkout in place, write the stamp
#   hive.sh rollout    [NODES] [DRY_RUN] [CHATS] [SWITCH]
#   hive.sh repoint    CONFIRM=1 [NODES]
#   hive.sh relaunch   CONFIRM=1 [NODES]
#
# A snapshot is the commit the hive daemon's checkout is on plus one binary patch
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
NODES="${NODES:-prep-air prep-max}"
DRY_RUN="${DRY_RUN:-1}"
CHATS="${CHATS:-0}"
SWITCH="${SWITCH:-1}"
CONFIRM="${CONFIRM:-0}"
# Never relaunched, whatever its state: matched against the happy and the agent session id.
HIVE_PROTECT="${HIVE_PROTECT:-6cb7151a-5ebc-4b29-9af6-dd20ad874c2e}"
HIVE_SCOPE="${HIVE_SCOPE:-packages/happy-cli packages/happy-wire package.json pnpm-lock.yaml pnpm-workspace.yaml .npmrc patches scripts/postinstall.cjs packages/*/package.json}"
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
resolve_snapshot() {
    local code stamped
    code="$(hive_code_dir)"
    HIVE_CODE="$code"
    stamped="$(stamp_of "$code")"
    snapshot_tree "$code"
    TREE_ID="$SNAP_ID"
    if [ -n "$stamped" ]; then
        if [ "$stamped" != "$TREE_ID" ]; then
            [ -f "$HIVE_STORE/$stamped/manifest.json" ] || die "the daemon runs stamped snapshot $stamped, but $HIVE_STORE/$stamped is gone"
            cp "$HIVE_STORE/$stamped/patch.diff" "$HIVE_STORE/$stamped/manifest.json" "$TMP/"
            SNAP_ID="$stamped"
            SNAP_COMMIT="$(jq -r .commit "$TMP/manifest.json")"
            SNAP_PATCH_SHA="$(jq -r .patchSha256 "$TMP/manifest.json")"
            SNAP_NOTE="stamped build of $code (the tree has moved on since: $TREE_ID; make hive-build to roll that)"
        else
            SNAP_NOTE="stamped build of $code, same as its tree"
        fi
        SNAP_STAMPED=1
    else
        SNAP_STAMPED=0
        SNAP_NOTE="UNSTAMPED: $code has no dist/hive-stamp.json, so this is its tree now, not necessarily what the daemon loaded (make hive-build CONFIRM=1)"
    fi
}

# --- remote helpers ---------------------------------------------------------------

# Runs hive-agent.mjs on a host with its own node: the agent rides in a heredoc,
# so the host's stdin carries both the bash prelude and the script.
agent_script() {
    local cmd="$1" ; shift
    cat <<EOF
export HIVE_PROTECT='$HIVE_PROTECT' HIVE_ROLE='${HIVE_ROLE:-node}' HIVE_NODE_NAME='${HIVE_NODE_NAME:-}' HIVE_LISTEN_MS='${HIVE_LISTEN_MS:-6000}'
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
    if [ "$1" = "$HIVE_HOST" ] || [ "$1" = local ]; then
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
        HIVE_ROLE=hive HIVE_NODE_NAME="$HIVE_HOST" agent_script status | on_host local || echo "{\"node\":\"$HIVE_HOST\",\"error\":\"agent failed\"}"
        local n
        for n in $NODES; do
            HIVE_ROLE=node HIVE_NODE_NAME="$n" agent_script status | on_host "$n" || echo "{\"node\":\"$n\",\"error\":\"ssh or agent failed\"}"
        done
    } > "$TMP/status.jsonl"
    # Compare against the snapshot a rollout would install, stamped or not.
    HIVE_SNAPSHOT_ID="$SNAP_ID" HIVE_SNAPSHOT_NOTE="($SNAP_NOTE)" HIVE_PROTECT="$HIVE_PROTECT" \
        node "$HERE/hive-agent.mjs" render < "$TMP/status.jsonl"
}

node_apply_script() {
    cat <<EOF
export HIVE_ID='$SNAP_ID' HIVE_COMMIT='$SNAP_COMMIT' HIVE_PATCH_SHA='$SNAP_PATCH_SHA'
export HIVE_HOST='$HIVE_HOST' HIVE_REPO='$SNAP_REPO' HIVE_STORE='$HIVE_STORE'
export HIVE_DRY_RUN='$DRY_RUN' HIVE_SWITCH='$SWITCH'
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
        node_apply_script | on_host "$n" || { say "-- $n FAILED"; rc=1; }
    done
    say ""
    say "Daemons are not touched by a rollout. Next, each gated:"
    say "  make hive-repoint CONFIRM=1 NODES='$NODES'          # back up the unit/plist, point it at ~/happy-hive/current, restart the daemon"
    say "  make hive-relaunch-chats CONFIRM=1 NODES='$NODES'   # relaunch idle chats onto the new code"
    if [ "$CHATS" = 1 ]; then
        say ""
        say "CHATS=1: relaunch plan (read-only):"
        for n in $NODES; do agent_script relaunch | on_host "$n" || true; done
    fi
    return $rc
}

cmd_build() {
    local code
    code="$(hive_code_dir)"
    if [ "$CONFIRM" != 1 ]; then
        cat <<EOF
hive-build refuses without CONFIRM=1. It rebuilds $code/packages/happy-cli in place
(npx tsc --noEmit + npx pkgroll for happy-wire and happy-cli, never pnpm build), which
replaces dist/index.mjs under the running hive daemon: a supervised daemon then exits 75
and systemd restarts it on the new bundle (chats keep running). Then it writes
dist/hive-stamp.json and stores the snapshot for hive-rollout.
  make hive-build CONFIRM=1
EOF
        exit 2
    fi
    snapshot_tree "$code"
    local pre="$SNAP_ID"
    say "building $code at snapshot $pre"
    ( cd "$code/packages/happy-wire" && npx --no-install tsc --noEmit && npx --no-install pkgroll )
    ( cd "$code/packages/happy-cli" && npx --no-install tsc --noEmit && npx --no-install pkgroll )
    snapshot_tree "$code"
    [ "$SNAP_ID" = "$pre" ] || die "the tree changed during the build ($pre -> $SNAP_ID); run it again"
    store_snapshot
    local f="$code/packages/happy-cli/dist/hive-stamp.json"
    if [ -f "$f" ]; then
        local t="$code/trash/$(date +%Y%m%d_%H%M%S)_hive-stamp"
        mkdir -p "$t"; mv "$f" "$t/"; echo "previous stamp, replaced by make hive-build on $(date)" > "$t/NOTE.txt"
    fi
    jq --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg on "$(hostname -s)" --arg node "$(node -v)" --arg dir "$code" \
        '. + {builtAt: $at, builtOn: $on, node: $node, dir: $dir}' "$TMP/manifest.json" > "$f.tmp"
    mv "$f.tmp" "$f"
    say "stamped $f: $SNAP_ID"
}

cmd_repoint() {
    local n rc=0
    if [ "$CONFIRM" != 1 ]; then
        say "hive-repoint refuses without CONFIRM=1 (it restarts each node's daemon). Plan:"
    fi
    for n in $NODES; do
        { echo "export HIVE_CONFIRM='$CONFIRM'"; cat "$HERE/node-repoint.sh"; } | on_host "$n" || rc=1
    done
    if [ "$CONFIRM" != 1 ]; then say "  make hive-repoint CONFIRM=1 NODES='$NODES'"; exit 2; fi
    return $rc
}

cmd_relaunch() {
    local n rc=0 flag=""
    [ "$CONFIRM" = 1 ] && flag="--confirm"
    [ "${HIVE_RELAUNCH_ALL:-0}" = 1 ] && flag="$flag --all"
    if [ "$CONFIRM" != 1 ]; then
        say "hive-relaunch-chats refuses without CONFIRM=1 (it SIGTERMs idle chats and resumes them). Plan:"
    fi
    for n in $NODES; do
        agent_script relaunch $flag | on_host "$n" || rc=1
    done
    if [ "$CONFIRM" != 1 ]; then say "  make hive-relaunch-chats CONFIRM=1 NODES='$NODES'"; exit 2; fi
    return $rc
}

case "${1:-}" in
    status) cmd_status ;;
    snapshot) cmd_snapshot ;;
    build) cmd_build ;;
    rollout) cmd_rollout ;;
    repoint) cmd_repoint ;;
    relaunch) cmd_relaunch ;;
    *) die "usage: hive.sh status|snapshot|build|rollout|repoint|relaunch" ;;
esac
