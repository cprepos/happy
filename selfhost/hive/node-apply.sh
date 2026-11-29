# node-apply.sh: build one hive snapshot on a node into ~/happy-hive/<id>/ (addons).
#
# Piped to the node by selfhost/hive/hive.sh as `ssh <node> /bin/bash -s`, with a
# prelude that sets the HIVE_* variables below. Written for bash 3.2 (macOS): no
# mapfile, no associative arrays, no ${var,,}.
#
# Never touches ~/happy or the running daemon. Each step leaves a marker in
# <id>/.hive/steps/, so a re-run resumes at the first unfinished step and a
# finished build is never redone. The last step switches ~/happy-hive/current,
# atomically (rename(2) of a fresh symlink), only when HIVE_SWITCH=1.
#
#   HIVE_ID HIVE_COMMIT HIVE_PATCH_SHA   the snapshot
#   HIVE_HOST HIVE_REPO HIVE_STORE       where to fetch it from (ssh), and its store dir there
#   HIVE_DRY_RUN=1                       print the steps and read-only checks, change nothing
#   HIVE_SWITCH=1                        switch ~/happy-hive/current after a good build
#   HIVE_NODE_BIN                        node to build and smoke-test with (default: the daemon's)
#   HIVE_INSTALL_ARGS                    extra pnpm install arguments (default: --filter happy...)
#   HIVE_LOCAL=1                         this host is the hive: read the repository and store directly, no ssh
#   HIVE_NODE_NAME                       the label for output (the ssh alias; hostname -s otherwise)

set -euo pipefail

: "${HIVE_ID:?}" "${HIVE_COMMIT:?}" "${HIVE_PATCH_SHA:?}" "${HIVE_HOST:?}" "${HIVE_REPO:?}" "${HIVE_STORE:?}"
DRY="${HIVE_DRY_RUN:-1}"
SWITCH="${HIVE_SWITCH:-1}"
ROOT="$HOME/happy-hive"
DIR="$ROOT/$HIVE_ID"
STEPS="$DIR/.hive/steps"
NODE_NAME="${HIVE_NODE_NAME:-$(hostname -s 2>/dev/null || hostname)}"
SSH_HIVE="ssh -n -o BatchMode=yes -o ConnectTimeout=10 $HIVE_HOST"
# One command on the hive: over ssh, or straight here when this is the hive.
on_hive() { if [ "${HIVE_LOCAL:-0}" = 1 ]; then /bin/bash -c "$1" </dev/null; else $SSH_HIVE "$1"; fi; }
[ "${HIVE_LOCAL:-0}" = 1 ] && SSH_HIVE="/bin/bash -c"

say() { printf '[%s] %s\n' "$NODE_NAME" "$*"; }
die() { say "ERROR: $*"; exit 1; }

# The node the daemon runs on: its ABI is what node_modules must match.
pick_node() {
    if [ -n "${HIVE_NODE_BIN:-}" ]; then echo "$HIVE_NODE_BIN"; return; fi
    local pid args bin
    pid="$(pgrep -f 'packages/happy-cli/dist/index.mjs daemon start-sync' 2>/dev/null | head -1 || true)"
    if [ -n "$pid" ]; then
        args="$(ps -o args= -p "$pid" 2>/dev/null || true)"
        bin="${args%% *}"
        case "$bin" in /*) [ -x "$bin" ] && { echo "$bin"; return; } ;; esac
        bin="$(command -v "$bin" 2>/dev/null || true)"
        [ -n "$bin" ] && { echo "$bin"; return; }
    fi
    echo "$HOME/happy/.node/bin/node"
}

sha256_of() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print $1}'; else shasum -a 256 "$1" | awk '{print $1}'; fi
}

NODE_BIN="$(pick_node)"
[ -x "$NODE_BIN" ] || die "node not found at $NODE_BIN"
NODE_DIR="$(dirname "$NODE_BIN")"
# Explicit PATH: the daemon's node first, then the isolated pnpm, then the system.
BUILD_PATH="$NODE_DIR:$HOME/happy/.node/bin:/usr/bin:/bin:/usr/sbin:/sbin"
INSTALL_ARGS="${HIVE_INSTALL_ARGS:---filter happy...}"

run_env() {
    env PATH="$BUILD_PATH" COREPACK_ENABLE_DOWNLOAD_PROMPT=0 SKIP_HAPPY_WIRE_BUILD=1 CI=1 "$@"
}

done_step() { [ -f "$STEPS/$1" ]; }
mark() { mkdir -p "$STEPS"; date -u +%Y-%m-%dT%H:%M:%SZ > "$STEPS/$1"; }

# step NAME DESCRIPTION SHOWN FUNC   (FUNC runs in $DIR; skipped when done; dry runs print SHOWN)
step() {
    local name="$1" what="$2" shown="$3"; shift 3
    if [ "$DRY" = "1" ]; then
        if [ -f "$STEPS/$name" ]; then say "  [done]  $what"; else
            say "  [would] $what"
            printf '%s\n' "$shown" | sed "s|^|[$NODE_NAME]           \$ |"
        fi
        return 0
    fi
    if done_step "$name"; then say "  [done]  $what"; return 0; fi
    say "  [run]   $what"
    # Not `( ... ) || die`: errexit is ignored inside anything tested by ||.
    local rc
    set +e; ( set -e; cd "$DIR"; "$@" ) </dev/null; rc=$?; set -e
    [ "$rc" -eq 0 ] || die "step '$name' failed (exit $rc): $what (rerun resumes here; or move $DIR to $ROOT/trash/ to start over)"
    mark "$name"
}

s_source() {
    # The commit, straight from the hive's repository, then the patch (tracked changes + untracked sources).
    on_hive "git -C '$HIVE_REPO' archive --format=tar '$HIVE_COMMIT'" | tar -xf - -C "$DIR"
    on_hive "cat '$HIVE_STORE/$HIVE_ID/patch.diff'" > "$DIR/.hive/patch.diff"
    on_hive "cat '$HIVE_STORE/$HIVE_ID/manifest.json'" > "$DIR/.hive/manifest.json"
    local got; got="$(sha256_of "$DIR/.hive/patch.diff")"
    [ "$got" = "$HIVE_PATCH_SHA" ] || { echo "patch sha256 $got != $HIVE_PATCH_SHA"; return 1; }
    if [ -s "$DIR/.hive/patch.diff" ]; then
        # No repository here (and none above, thanks to the ceiling): git apply works as a plain patch tool.
        GIT_CEILING_DIRECTORIES="$ROOT" git apply --whitespace=nowarn "$DIR/.hive/patch.diff"
    fi
}
s_install()   { run_env pnpm install --frozen-lockfile $INSTALL_ARGS; }
s_wire()      { cd packages/happy-wire && run_env npx --no-install tsc --noEmit && run_env npx --no-install pkgroll; }
s_typecheck() { cd packages/happy-cli && run_env npx --no-install tsc --noEmit; }
s_bundle()    { cd packages/happy-cli && run_env npx --no-install pkgroll; }
s_stamp() {
    HIVE_BUILT_ON="$NODE_NAME" run_env "$NODE_BIN" -e '
        const fs = require("fs");
        const m = JSON.parse(fs.readFileSync(".hive/manifest.json", "utf8"));
        const stamp = { ...m, builtAt: new Date().toISOString(), builtOn: process.env.HIVE_BUILT_ON, node: process.version, dir: process.cwd() };
        const f = "packages/happy-cli/dist/hive-stamp.json";
        fs.writeFileSync(f + ".tmp", JSON.stringify(stamp, null, 2) + "\n");
        fs.renameSync(f + ".tmp", f);'
}
s_smoke() {
    # A scratch HAPPY_HOME_DIR: --version must not read or write the node's ~/.happy.
    mkdir -p .hive/smoke-home
    local out; out="$(HAPPY_HOME_DIR="$DIR/.hive/smoke-home" run_env "$NODE_BIN" packages/happy-cli/bin/happy.mjs --version 2>&1)" || { echo "$out"; return 1; }
    echo "$out" | sed 's/^/          /'
    echo "$out" | grep -q '^happy version:' || { echo "no 'happy version:' line"; return 1; }
}

say "snapshot $HIVE_ID -> $DIR"
say "  node $NODE_BIN ($("$NODE_BIN" -v 2>/dev/null || echo '?')), PATH=$BUILD_PATH"
if [ "$DRY" = "1" ]; then
    say "  DRY RUN: nothing below is changed"
    if on_hive "test -d '$HIVE_REPO/.git' && git -C '$HIVE_REPO' cat-file -e '$HIVE_COMMIT^{commit}'" 2>/dev/null; then
        say "  check   $([ "${HIVE_LOCAL:-0}" = 1 ] && echo "local repository $HIVE_REPO" || echo "ssh $HIVE_HOST reachable"), commit ${HIVE_COMMIT:0:12} present there"
    else
        say "  check   FAILED: $HIVE_HOST or commit $HIVE_COMMIT not available from this node"
    fi
    if [ "${HIVE_ID_IN_STORE:-1}" = 1 ]; then
        on_hive "test -f '$HIVE_STORE/$HIVE_ID/patch.diff'" 2>/dev/null && say "  check   snapshot $HIVE_ID in the hive's store" || say "  check   snapshot $HIVE_ID not in the hive's store yet (stored by the real run before any node fetches it)"
    fi
    p="$(PATH="$BUILD_PATH" command -v pnpm 2>/dev/null || true)"
    [ -n "$p" ] && say "  check   pnpm $p ($(PATH="$BUILD_PATH" pnpm -v 2>/dev/null || echo '?'))" || say "  check   FAILED: no pnpm on $BUILD_PATH"
    say "  check   free space in \$HOME: $(df -h "$HOME" | awk 'NR==2{print $4}')"
    if [ -f "$DIR/.hive/done" ]; then say "  state   $DIR is a finished build"
    elif [ -d "$DIR" ]; then say "  state   $DIR exists, partial: resumes at the first step not marked done"
    else say "  state   $DIR absent: fresh build"; fi
    say "  current ~/happy-hive/current -> $(readlink "$ROOT/current" 2>/dev/null || echo '(none)')"
fi

if [ "$DRY" != "1" ]; then mkdir -p "$DIR/.hive"; fi

if [ -f "$DIR/.hive/done" ] && [ "$DRY" != "1" ]; then
    say "  [done]  build finished earlier ($(cat "$DIR/.hive/done"))"
else
    E="cd $DIR && env PATH=$BUILD_PATH COREPACK_ENABLE_DOWNLOAD_PROMPT=0 SKIP_HAPPY_WIRE_BUILD=1 CI=1"
    step source "fetch ${HIVE_COMMIT:0:12} over ssh from $HIVE_HOST, apply the snapshot patch (sha256 ${HIVE_PATCH_SHA:0:12})" \
"mkdir -p $DIR/.hive
$SSH_HIVE \"git -C '$HIVE_REPO' archive --format=tar '$HIVE_COMMIT'\" | tar -xf - -C $DIR
$SSH_HIVE \"cat '$HIVE_STORE/$HIVE_ID/patch.diff'\" > $DIR/.hive/patch.diff   # + manifest.json
test \$(sha256 $DIR/.hive/patch.diff) = $HIVE_PATCH_SHA
cd $DIR && GIT_CEILING_DIRECTORIES=$ROOT git apply --whitespace=nowarn .hive/patch.diff   # when non-empty" s_source
    step install "pnpm install --frozen-lockfile (SKIP_HAPPY_WIRE_BUILD=1: happy-wire is built next, never with pnpm build)" \
"$E pnpm install --frozen-lockfile $INSTALL_ARGS" s_install
    step wire "happy-wire: type check and bundle" \
"$E sh -c 'cd packages/happy-wire && npx --no-install tsc --noEmit && npx --no-install pkgroll'" s_wire
    step typecheck "happy-cli: type check, stopping on any error" \
"$E sh -c 'cd packages/happy-cli && npx --no-install tsc --noEmit'" s_typecheck
    step bundle "happy-cli: bundle with pkgroll (never pnpm build)" \
"$E sh -c 'cd packages/happy-cli && npx --no-install pkgroll'" s_bundle
    step stamp "write the stamp" \
"$NODE_BIN -e '...'   # .hive/manifest.json + builtAt/builtOn/node -> packages/happy-cli/dist/hive-stamp.json (tmp + rename)" s_stamp
    step smoke "smoke test, with a scratch HAPPY_HOME_DIR so ~/.happy is not read or written" \
"$E HAPPY_HOME_DIR=$DIR/.hive/smoke-home $NODE_BIN packages/happy-cli/bin/happy.mjs --version   # must print 'happy version:'" s_smoke
    if [ "$DRY" != "1" ]; then date -u +%Y-%m-%dT%H:%M:%SZ > "$DIR/.hive/done"; fi
fi

if [ "$SWITCH" != "1" ]; then
    say "  [skip]  ~/happy-hive/current not switched (SWITCH=0)"
    exit 0
fi
if [ "$DRY" = "1" ]; then
    say "  [would] switch ~/happy-hive/current -> $HIVE_ID atomically"
    say "          \$ cp -P $ROOT/current $ROOT/trash/<ts>_current/   # when it exists, with a NOTE.txt"
    say "          \$ ln -s $HIVE_ID $ROOT/.current.<pid> && $NODE_BIN -e 'fs.renameSync(...)' $ROOT/.current.<pid> $ROOT/current"
    exit 0
fi
prev="$(readlink "$ROOT/current" 2>/dev/null || true)"
if [ "$prev" = "$HIVE_ID" ]; then
    say "  [done]  ~/happy-hive/current already -> $HIVE_ID"
    exit 0
fi
if [ -n "$prev" ] || [ -e "$ROOT/current" ]; then
    t="$ROOT/trash/$(date +%Y%m%d_%H%M%S)_current"
    mkdir -p "$t"
    cp -P "$ROOT/current" "$t/current"
    printf 'current pointed at %s; switched to %s by hive-rollout on %s.\n' "${prev:-?}" "$HIVE_ID" "$(date)" > "$t/NOTE.txt"
fi
ln -s "$HIVE_ID" "$ROOT/.current.$$"
"$NODE_BIN" -e 'require("fs").renameSync(process.argv[1], process.argv[2])' "$ROOT/.current.$$" "$ROOT/current"
say "  [run]   ~/happy-hive/current -> $HIVE_ID (was ${prev:-none}). The daemon keeps its code until make hive-repoint."
