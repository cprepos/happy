# node-services.sh: restart the long-running services a host runs from this repo onto the hive
# snapshot, or check them (addons). What there is, and in which order, is the service registry
# (hive/services.reg, passed as HIVE_REGISTRY): each row this host runs names a restart_<fn> and a
# check_<fn> below.
#
# Piped to each host by `make hive-services` / `make hive-ready` / update-all as `/bin/bash -s`
# (over ssh for a node, locally on the hive). bash 3.2 safe. Never signals a chat or the CLI
# daemon (the repoint step owns it).
#
# HIVE_SERVICES_MODE=restart (the default): every restart_<fn> of this host's rows, once each, in
# registry order. Without HIVE_CONFIRM=1 it only prints the plan. A real failure stops it; a piece
# that stays busy past its bounded wait is left running and reported NOT READY (a tab-separated
# "@@hive-notready host piece why" line, which update-all retries at the end), never forced
# unless HIVE_FORCE=1 (make FORCE=1: restart busy pieces without waiting; still never SIGKILL).
#
# HIVE_SERVICES_MODE=list: this host's registry rows as "@@hive-list" lines (the up-front list).
#
# HIVE_SERVICES_MODE=check: one tab-separated "@@hive-ready host service code started health status
# note" line per service (make hive-ready). status is OK, NOT READY, or external (not built from
# this repo: reported only).
#
# The hive (Linux, compose project happy-browser): its containers bind-mount the hive's
# checkout (HIVE_SERVICES_SRC), which is the snapshot's source, so a restart loads the snapshot.
# What each loaded is recorded in ~/happy-hive/services/<name>.json at its restart; without a
# record, a source file newer than the container's start counts as a change. A change in the
# compose config itself (its config hash against the container's label) recreates the service
# through browser.mk instead. Order: docker-proxy, launcher, controller, browser-node, bridge
# (through make browser-bridge-restart: it releases the held links on the way down; pods stay
# and the new bridge adopts them), then each per-chat pod, one at a time.
#
# Graceful (browser-stack/browser/scripts/stack-restart.mjs does the checks): a piece restarts
# only once it is idle, waiting at most HIVE_BROWSER_WAIT s (120). Idle means: docker-proxy and
# launcher, no pod starting, stopping or restarting; controller and browser-node (the shared
# browser), no live session in it; the bridge, also no request in flight, no held link (a human
# takeover or a pending approval) and no live view open. After the bridge: healthy, the same
# pods with the same chats and session ids as before, the running stdio MCP servers still up,
# and a new one lists the browser's tools through it. A pod (POST /api/pod/restart on the
# bridge): once no browser call, approval or takeover is pending and no live view is open, its
# login is saved and it is recreated under the same name, slot, chat and agent instance id on
# the same profile dir; its session comes back under the same id with the same tabs and the
# same tab in front. A spare pod is just replaced.
#
# A Mac node (launchd): the voice jobs (com.happy.livekit, voice-stt, voice-tts, voice-agent)
# run from the code dir their plist names (~/happy at first). A changed job's plist is copied to
# ~/happy/trash/<ts>_hive-services/, pointed at the snapshot's resolved dir ~/happy-hive/<id>
# (never the `current` link: the agent's worker processes re-import their modules, and a
# switch of `current` under them would mix two versions), with the venvs kept where they are
# (python, livekit-server: untouched). A changed requirements.txt is installed into that venv
# with uv first. Then bootout, bootstrap, and the checks: a new pid, on the snapshot, healthy
# (GET /health, livekit's GET /), still up 20 s later.
#
# Env: HIVE_CONFIRM, HIVE_NODE_NAME, HIVE_EXPECT_ID (the snapshot; on a node, current must be
# it), HIVE_ROLE (hive|node), HIVE_SERVICES_SRC and HIVE_SELFHOST_DIR (the hive's checkout),
# HIVE_SERVICES_MODE (restart|check), HIVE_REGISTRY (services.reg; default: the file beside this
# script), HIVE_ONLY (registry service names, plus browser-pod-<slot>: only those; empty: all),
# HIVE_RUN_START (epoch s: a restarted service must have started after it), HIVE_BROWSER_RESTART
# (always|changed), HIVE_BROWSER_WAIT (s), HIVE_BROWSER_ONLY (make hive-browser-restart's old
# spelling: browser piece names, e.g. "launcher bridge pod-3"), HIVE_AGENT_VERSION, HIVE_AGENT_DIST (the
# hive's dist/bin), HIVE_AGENT_SHA_LINUX_X64, HIVE_AGENT_SHA_DARWIN_ARM64, HIVE_AGENT_WAIT (s),
# HIVE_AGENT_FINISH (s), HIVE_HIVE_HOST (where a node scp's the build from).

set -euo pipefail
CONFIRM="${HIVE_CONFIRM:-0}"
NODE_NAME="${HIVE_NODE_NAME:-$(hostname -s 2>/dev/null || hostname)}"
EXPECT="${HIVE_EXPECT_ID:-}"
ROLE="${HIVE_ROLE:-node}"
MODE="${HIVE_SERVICES_MODE:-restart}"
ONLY="${HIVE_ONLY:-}"
RUN_START="${HIVE_RUN_START:-0}"
FORCE="${HIVE_FORCE:-0}"
OS="$(uname -s)"
say() { printf '[%s] %s\n' "$NODE_NAME" "$*"; }
die() { say "ERROR: $*"; exit 1; }
WORK="$(mktemp -d "${TMPDIR:-/tmp}/hive-services.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
TS="$(date +%Y%m%d_%H%M%S)"
TRASH="$HOME/happy/trash/${TS}_hive-services"
REC_DIR="$HOME/happy-hive/services"
CHANGED=0
DEFERRED=0
BROWSER_RESTART="${HIVE_BROWSER_RESTART:-always}"
BROWSER_WAIT="${HIVE_BROWSER_WAIT:-120}"
BROWSER_ONLY="${HIVE_BROWSER_ONLY:-}"
case "$MODE" in restart|check|list) ;; *) die "HIVE_SERVICES_MODE must be restart, check or list, not $MODE" ;; esac
case "$BROWSER_RESTART" in always|changed) ;; *) die "BROWSER_RESTART must be always or changed, not $BROWSER_RESTART" ;; esac
case "$BROWSER_WAIT" in ''|*[!0-9]*) die "HIVE_BROWSER_WAIT must be a number of seconds" ;; esac
case "$RUN_START" in ''|*[!0-9]*) die "HIVE_RUN_START must be an epoch in seconds" ;; esac

REGISTRY="${HIVE_REGISTRY:-}"
if [ -z "$REGISTRY" ] && [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "$(dirname "${BASH_SOURCE[0]}")/services.reg" ]; then
    REGISTRY="$(cat "$(dirname "${BASH_SOURCE[0]}")/services.reg")"
fi
[ -n "$REGISTRY" ] || die "no service registry: HIVE_REGISTRY is empty and there is no services.reg beside this script"

sha_stdin() { if command -v sha256sum >/dev/null 2>&1; then sha256sum | awk '{print $1}'; else shasum -a 256 | awk '{print $1}'; fi; }
sha_file() { sha_stdin < "$1"; }

# list_files BASE REL...: the source files under BASE (tests, caches, venvs and modules left out).
list_files() {
    local base="$1" r
    shift
    for r in "$@"; do
        if [ -d "$base/$r" ]; then
            (cd "$base" && find "$r" \( -name test -o -name tests -o -name __pycache__ -o -name node_modules -o -name .venv \) -prune \
                -o -type f ! -name '*.pyc' ! -name '.DS_Store' -print)
        else
            printf '%s\n' "$r"
        fi
    done | LC_ALL=C sort -u
}
# file_sums BASE < list: "<sha256>  <path>" per file ("missing" for a file BASE lacks).
file_sums() {
    local f
    while IFS= read -r f; do
        if [ -f "$1/$f" ]; then printf '%s  %s\n' "$(sha_file "$1/$f")" "$f"; else printf 'missing  %s\n' "$f"; fi
    done
}
# differing A B: the paths whose sums differ between two file_sums outputs.
differing() { { diff "$1" "$2" 2>/dev/null || true; } | sed -n 's/^[<>] [^ ]*  //p' | LC_ALL=C sort -u | tr '\n' ' '; }

backup() { # backup FILE
    mkdir -p "$TRASH"
    cp -p "$1" "$TRASH/"
    printf 'Copy of %s taken by make hive-services on %s, before pointing it at %s.\nRestore: cp -p %s %s, then launchctl bootout and bootstrap it.\n' \
        "$1" "$(date)" "${SNAP:-the snapshot}" "$TRASH/$(basename "$1")" "$1" >> "$TRASH/NOTE.txt"
    say "    backed up $1 -> $TRASH/"
}

record() { # record NAME HASH
    mkdir -p "$REC_DIR"
    printf '{"service":"%s","hash":"%s","snapshot":"%s","source":"%s","at":"%s"}\n' "$1" "$2" "${EXPECT:-}" "${SRC:-${SNAP:-}}" \
        "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$REC_DIR/$1.json.tmp"
    mv "$REC_DIR/$1.json.tmp" "$REC_DIR/$1.json"
}
recorded_hash() { { sed -n 's/.*"hash":"\([0-9a-f]*\)".*/\1/p' "$REC_DIR/$1.json" 2>/dev/null || true; } | head -1; }
recorded_field() { { sed -n "s/.*\"$2\":\"\\([^\"]*\\)\".*/\\1/p" "$REC_DIR/$1.json" 2>/dev/null || true; } | head -1; }

# --- the registry ---------------------------------------------------------------------------

in_list() { case " $2 " in *" $1 "*) return 0 ;; esac; return 1; }
has_prefix() { case " $2" in *" $1"*) return 0 ;; esac; return 1; }
host_matches() {
    case "$1" in
        all) return 0 ;;
        hive) [ "$ROLE" = hive ] ;;
        node) [ "$ROLE" != hive ] ;;
        mac) [ "$ROLE" != hive ] && [ "$OS" = Darwin ] ;;
        linux-node) [ "$ROLE" != hive ] && [ "$OS" = Linux ] ;;
        *) [ "$1" = "$NODE_NAME" ] ;;
    esac
}
# This host's rows: "service build restart check", in registry order.
reg_rows() {
    local h s b r c rest
    printf '%s\n' "$REGISTRY" | sed 's/#.*//' | while read -r h s b r c rest; do
        [ -n "$c" ] || continue
        host_matches "$h" && printf '%s %s %s %s\n' "$s" "$b" "$r" "$c"
    done
}
# wanted SERVICE: in this pass (HIVE_ONLY and BROWSER_ONLY empty: everything).
wanted() {
    local s="$1" b
    case "$s" in browser-node) b=browser-node ;; agent-browser-mcp) b=agent-mcp ;; browser-*) b="${s#browser-}" ;; *) b="$s" ;; esac
    if [ -n "$ONLY" ] && ! in_list "$s" "$ONLY"; then
        [ "$s" = browser-pods ] && has_prefix browser-pod- "$ONLY" || return 1
    fi
    if [ -n "$BROWSER_ONLY" ] && ! in_list "$b" "$BROWSER_ONLY"; then
        [ "$s" = browser-pods ] && has_prefix pod- "$BROWSER_ONLY" || return 1
    fi
    return 0
}
wanted_pod() { # wanted_pod SLOT
    if [ -n "$ONLY" ]; then in_list browser-pods "$ONLY" || in_list "browser-pod-$1" "$ONLY" || return 1; fi
    if [ -n "$BROWSER_ONLY" ]; then in_list "pod-$1" "$BROWSER_ONLY" || return 1; fi
    return 0
}
# A piece left running because it stayed busy (or could not be restarted here): NOT READY.
notready() { # notready PIECE WHY
    printf '@@hive-notready\t%s\t%s\t%s\n' "$NODE_NAME" "$1" "$2"
    say "  NOT READY $1: $2"
    DEFERRED=$((DEFERRED + 1))
}
# One readiness row. ready SERVICE CODE STARTED HEALTH STATUS [NOTE]
ready() { printf '@@hive-ready\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$NODE_NAME" "$1" "${2:--}" "${3:--}" "${4:--}" "$5" "${6:-}"; }

# Process and container start times, as epoch seconds; iso EPOCH for the table.
pid_epoch() {
    local e d=0 h=0 m=0 s=0 a b c
    e="$(ps -o etime= -p "$1" 2>/dev/null | tr -d ' ')"
    [ -n "$e" ] || return 1
    case "$e" in *-*) d="${e%%-*}"; e="${e#*-}" ;; esac
    IFS=: read -r a b c <<EOF
$e
EOF
    if [ -n "$c" ]; then h="$a"; m="$b"; s="$c"; else m="$a"; s="$b"; fi
    echo $(( $(date +%s) - ((10#$d * 24 + 10#$h) * 60 + 10#$m) * 60 - 10#$s ))
}
iso() { [ -n "${1:-}" ] || { echo -; return; }; date -d "@$1" +%Y-%m-%dT%H:%M:%S 2>/dev/null || date -r "$1" +%Y-%m-%dT%H:%M:%S; }
docker_epoch() { date -d "$(docker inspect -f '{{.State.StartedAt}}' "$1")" +%s; }
# fresh EPOCH: started after this update-all run began (always true outside a run).
fresh() { [ "$RUN_START" = 0 ] || [ "${1:-0}" -ge "$RUN_START" ]; }
STALE="started before this update-all run: not restarted"

stamp_in() { { sed -n 's/^ *"id": *"\([^"]*\)".*/\1/p' "$1/packages/happy-cli/dist/hive-stamp.json" 2>/dev/null || true; } | head -1; }
http_ok() { curl -fsS --max-time "${2:-5}" -o /dev/null "$1" 2>/dev/null; }

# ============================================================================================
# Every host: the CLI daemon (restarted by the repoint step; checked here).
# ============================================================================================
check_daemon() {
    local pid args dir stamp started st=OK note=""
    pid="$(pgrep -f 'packages/happy-cli/dist/index.mjs daemon start-sync' 2>/dev/null | head -1 || true)"
    if [ -z "$pid" ]; then ready "$1" - - "not running" "NOT READY" "no happy-cli daemon (make hive-repoint)"; return; fi
    args="$(ps -o args= -p "$pid")"
    dir="$(printf '%s\n' "$args" | tr ' ' '\n' | sed -n 's#/packages/happy-cli/dist/index\.mjs$##p' | head -1)"
    stamp="$(stamp_in "$dir")"
    started="$(pid_epoch "$pid" || true)"
    if [ -n "$EXPECT" ] && [ "$stamp" != "$EXPECT" ]; then st="NOT READY"; note="runs ${stamp:-an unstamped build} ($dir), not $EXPECT"
    elif ! fresh "$started"; then st="NOT READY"; note="$STALE"
    else note="$dir"; fi
    ready "$1" "${stamp:-unstamped}" "$(iso "$started")" "pid $pid" "$st" "$note"
}

# ============================================================================================
# The hive.
# ============================================================================================
if [ "$ROLE" = hive ]; then
    SRC="${HIVE_SERVICES_SRC:?}"
    SELFHOST="${HIVE_SELFHOST_DIR:?}"
    BDIR="$(cd "$SRC/browser-stack/browser" && pwd -P)"
fi
# The graceful checks and the pod restarts (stdin closed: this script itself is on stdin).
sr() { node "$BDIR/scripts/stack-restart.mjs" "$@" < /dev/null; }
mk() { env -u DRY_RUN -u CONFIRM -u FORCE make -s -C "$SELFHOST" --no-print-directory "$@" < /dev/null; }

# --- happy-server-rs (built and restarted by the hive-server step; checked here) -----------
check_server() {
    local c run img health started st=OK note="" rec
    c="$(docker ps -a --filter label=com.docker.compose.project=happy-selfhost --filter label=com.docker.compose.service=happy-server-rs --format '{{.ID}}' | head -1)"
    [ -n "$c" ] || { ready "$1" - - "no container" "NOT READY" "make hive-server"; return; }
    run="$(docker inspect -f '{{.Image}}' "$c")"
    img="$(docker image inspect -f '{{.Id}}' happy-selfhost/happy-server-rs:latest 2>/dev/null || true)"
    health="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$c")"
    started="$(docker_epoch "$c")"
    rec="$(recorded_field happy-server-rs snapshot)"
    http_ok http://127.0.0.1:3005/health && health="$health, /health ok" || { st="NOT READY"; note="GET /health failed"; }
    case "$health" in healthy*) ;; *) st="NOT READY"; note="${note:-container $health}" ;; esac
    if [ "$st" = OK ]; then
        if [ "$run" != "$img" ]; then st="NOT READY"; note="runs image ${run:7:12}, the built image is ${img:7:12}"
        elif [ -z "$rec" ]; then st="NOT READY"; note="no build record: not built from a snapshot yet (make hive-server)"
        elif [ "$(recorded_field happy-server-rs image)" != "$run" ]; then st="NOT READY"; note="the recorded build is image $(recorded_field happy-server-rs image | cut -c8-19), it runs ${run:7:12}"
        elif [ -n "$EXPECT" ] && [ "$rec" != "$EXPECT" ]; then st="NOT READY"; note="built from $rec, not $EXPECT"
        elif ! fresh "$started"; then st="NOT READY"; note="$STALE"
        else note="image ${run:7:12}"; fi
    fi
    ready "$1" "${rec:-?}" "$(iso "$started")" "$health" "$st" "$note"
}

# --- the browser stack's local images (acl-tools for the launcher, node-chrome for the node) ----
# Rebuilt by make browser-images when their build context changed; a new image id changes the
# compose config of the services that run it, which restart_browser_stack then recreates.
restart_browser_images() {
    local line
    if [ "$CONFIRM" != 1 ]; then
        mk browser-images BROWSER_IMAGES_PLAN=1 2>&1 | sed 's/^/  image /'
        return 0
    fi
    mk browser-images > "$WORK/images.out" 2>&1 || { sed 's/^/    /' "$WORK/images.out"; die "make browser-images failed"; }
    while IFS= read -r line; do
        say "  image $line"
        case "$line" in *": rebuilt "*) CHANGED=$((CHANGED + 1)) ;; esac
    done < "$WORK/images.out"
}

check_browser_images() {
    local plan svc tag id run st note name
    mk browser-images BROWSER_IMAGES_PLAN=1 > "$WORK/images.plan" 2>&1 || { ready "$1" - - "?" "NOT READY" "make browser-images failed"; return; }
    mk browser-images-check > "$WORK/images.check" 2>&1 || { ready "$1" - - "?" "NOT READY" "make browser-images-check failed"; return; }
    while read -r svc tag id run; do
        name="$( [ "$svc" = launcher ] && echo acl-tools || echo node-chrome)"
        plan="$(grep "^$name: " "$WORK/images.plan" || true)"
        st=OK; note="$tag"
        case "$plan" in
            *"would rebuild"*) st="NOT READY"; note="${plan#*: }" ;;
        esac
        if [ "$st" = OK ] && [ "$run" != "$id" ]; then st="NOT READY"; note="happy-browser-$svc-1 runs image ${run:7:12}, $tag is ${id:7:12} (the services step recreates it)"; fi
        ready "browser-image-$name" "${id:7:12}" - "$svc runs ${run:7:12}" "$st" "$note"
    done < "$WORK/images.check"
}

# --- the browser stack ------------------------------------------------------------------------
browser_svc_of() { case "$1" in browser-node) echo browser-node ;; *) echo "${1#browser-}" ;; esac; }
browser_srcs() {
    case "$1" in
        docker-proxy) echo "docker-proxy" ;;
        # What the launcher reads at start; a pod's own mounts are read when the pod starts.
        launcher)     echo "launcher compose.browser.yml seccomp scripts/screen-capture.py" ;;
        controller)   echo "controller-patch/happy_live_frames.py" ;;
        browser-node) echo "kiosk/policy.json kiosk/fluxbox kiosk/happy-kiosk.mjs scripts/browser-node-entrypoint.sh" ;;
        bridge)       echo "bridge" ;;
    esac
}
# The compose config each service would get now, once per run.
browser_config_hashes() {
    [ -f "$WORK/config-hashes" ] && return 0
    mk browser-config-hash > "$WORK/config-hashes" 2>"$WORK/config-hash.err" \
        || { sed 's/^/    /' "$WORK/config-hash.err"; rm -f "$WORK/config-hashes"; die "make browser-config-hash failed"; }
}
# browser_state SVC CONTAINER: sets h rec changed why want have drift for that service.
browser_state() {
    local svc="$1" c="$2" started newest f i files=""
    # shellcheck disable=SC2046
    list_files "$BDIR" $(browser_srcs "$svc") > "$WORK/$svc.files"
    file_sums "$BDIR" < "$WORK/$svc.files" > "$WORK/$svc.sums"
    h="$(sha_stdin < "$WORK/$svc.sums")"
    rec="$(recorded_hash "browser-$svc")"
    changed=0; why=""
    if [ -n "$rec" ]; then
        [ "$rec" = "$h" ] || { changed=1; why="its sources changed since its last restart by the hive (sha ${rec:0:12} -> ${h:0:12})"; }
    else
        started="$(docker_epoch "$c")"
        newest=0
        while IFS= read -r f; do
            [ -f "$BDIR/$f" ] || continue
            i="$(stat -c %Y "$BDIR/$f")"; [ "$i" -gt "$newest" ] && newest="$i" && files="$f"
        done < "$WORK/$svc.files"
        [ "$newest" -le "$started" ] || { changed=1; why="no record; $files (and maybe more) is newer than the container's start"; }
    fi
    browser_config_hashes
    want="$(awk -v s="$svc" '$1 == s {print $2}' "$WORK/config-hashes")"
    have="$(docker inspect -f '{{index .Config.Labels "com.docker.compose.config-hash"}}' "$c")"
    drift=0
    [ -n "$want" ] && [ "$want" != "$have" ] && drift=1
    return 0
}
browser_running() { [ -n "$(docker ps -q --filter label=com.docker.compose.project=happy-browser --filter label=com.docker.compose.service=bridge | head -1)" ]; }
browser_from_checkout() {
    local c wd
    c="$(docker ps -q --filter label=com.docker.compose.project=happy-browser --filter label=com.docker.compose.service=bridge | head -1)"
    wd="$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project.working_dir"}}' "$c")"
    [ "$(cd "$wd" 2>/dev/null && pwd -P)" = "$BDIR" ] || die "the browser stack runs from $wd, not this checkout's $BDIR; refusing"
}

restart_browser_stack() {
    local svc name c h rec changed why drift want have before after i health out rc mcp_before mcp_left slot pstate pchat label npods
    local launcher_ok=1
    # gate SVC: wait (bounded) until SVC may restart. 0: go; 1: still busy, reported NOT READY, left running.
    gate() {
        local o r=0
        if [ "$FORCE" = 1 ]; then say "    FORCE=1: $1 restarts without waiting until it is idle"; return 0; fi
        case "$1" in
            docker-proxy|launcher) o="$(sr drain launcher "$BROWSER_WAIT" 2>&1)" || r=$? ;;
            controller|browser-node) o="$(sr controller-idle "$BROWSER_WAIT" 2>&1)" || r=$? ;;
            bridge) o="$(sr drain bridge "$BROWSER_WAIT" 2>&1)" || r=$? ;;
        esac
        if [ "$r" = 0 ]; then say "    $o"; return 0; fi
        if [ "$r" = 3 ]; then notready "$2" "$o; left running"; return 1; fi
        say "    $o"; die "the idle check for $1 failed"
    }
    idle_means() {
        case "$1" in
            docker-proxy|launcher) echo "no pod starting, stopping or restarting" ;;
            controller|browser-node) echo "no live session in the shared browser" ;;
            bridge) echo "no request in flight, no held link (takeover or approval), no live view open, no pod moving" ;;
        esac
    }
    if ! browser_running; then
        for svc in docker-proxy launcher controller browser-node bridge; do
            name="$( [ "$svc" = browser-node ] && echo browser-node || echo "browser-$svc")"
            wanted "$name" && notready "$name" "the browser stack (compose project happy-browser) is not running; make browser-up starts it"
        done
        BRIDGE_DEFERRED=1
        return 0
    fi
    browser_from_checkout
    say "  browser stack: compose project happy-browser from $BDIR (the hive's checkout)"
    for svc in docker-proxy launcher controller browser-node bridge; do
        name="$( [ "$svc" = browser-node ] && echo browser-node || echo "browser-$svc")"
        wanted "$name" || continue
        c="happy-browser-$svc-1"
        if ! docker inspect "$c" >/dev/null 2>&1; then
            notready "$name" "no container $c (make browser-up creates it)"
            [ "$svc" = launcher ] && launcher_ok=0
            [ "$svc" = bridge ] && BRIDGE_DEFERRED=1
            continue
        fi
        browser_state "$svc" "$c"
        if [ "$changed" = 0 ] && [ "$drift" = 0 ]; then
            if [ "$BROWSER_RESTART" = changed ]; then
                say "  $svc: up to date (sources sha ${h:0:12}, compose config unchanged); not restarted (BROWSER_RESTART=changed)"
                [ -n "$rec" ] || [ "$CONFIRM" != 1 ] || record "browser-$svc" "$h"
                continue
            fi
            say "  $svc: up to date (sources sha ${h:0:12}, compose config unchanged); restarting anyway (BROWSER_RESTART=always)"
        fi
        [ "$changed" = 1 ] && say "  $svc: $why"
        [ "$drift" = 1 ] && say "  $svc: compose config changed (container ${have:0:12}, compose now ${want:0:12})"
        case "$svc" in
            bridge) say "    $([ "$CONFIRM" = 1 ] && echo running || echo 'would run'): make browser-bridge-restart$([ "$drift" = 1 ] && echo ' BRIDGE_ENV=1') (releases the held links; pods stay, the new bridge adopts them)" ;;
            browser-node) say "    $([ "$CONFIRM" = 1 ] && echo restarting || echo 'would restart') the shared browser node$([ "$drift" = 1 ] && echo ' (recreate)'): its browser and any session in it restart; per-chat pods are not touched" ;;
            *) say "    $([ "$CONFIRM" = 1 ] && echo 'restarting' || echo 'would restart') $c$([ "$drift" = 1 ] && echo ' (recreate: make browser-svc-recreate)')" ;;
        esac
        if [ "$CONFIRM" != 1 ]; then
            say "    once idle ($(idle_means "$svc"); waits up to ${BROWSER_WAIT} s, else NOT READY: busy, retried at the end)$([ "$svc" = bridge ] && echo '; then checks: healthy, the same pods, chats and session ids, the stdio MCP servers still up and a new one listing the tools')"
            CHANGED=$((CHANGED + 1)); continue
        fi
        if ! gate "$svc" "$name"; then
            [ "$svc" = launcher ] && launcher_ok=0
            [ "$svc" = bridge ] && BRIDGE_DEFERRED=1
            continue
        fi
        if [ "$svc" = bridge ]; then
            sr snapshot "$WORK/sessions.json" | sed 's/^/      before: /' || die "reading the bridge's sessions failed"
            mcp_before="$(pgrep -f 'bridge/mcp\.mjs' | LC_ALL=C sort || true)"
        fi
        before="$(docker inspect -f '{{.Id}} {{.State.StartedAt}}' "$c")"
        if [ "$svc" = bridge ]; then
            mk browser-bridge-restart $([ "$drift" = 1 ] && echo BRIDGE_ENV=1) 2>&1 | sed 's/^/      /' || die "make browser-bridge-restart failed"
        elif [ "$drift" = 1 ]; then
            mk browser-svc-recreate BROWSER_SVC="$svc" 2>&1 | sed 's/^/      /' || die "make browser-svc-recreate BROWSER_SVC=$svc failed"
        else
            docker restart -t 20 "$c" >/dev/null
        fi
        health=""
        for i in $(seq 1 60); do
            health="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$c" 2>/dev/null || true)"
            [ "$health" = healthy ] && break
            sleep 2
        done
        after="$(docker inspect -f '{{.Id}} {{.State.StartedAt}}' "$c" 2>/dev/null || true)"
        [ -n "$after" ] && [ "$after" != "$before" ] || die "$c did not restart"
        [ "$health" = healthy ] || die "$c is $health 120 s after its restart, not healthy"
        [ "$(docker inspect -f '{{index .Config.Labels "com.docker.compose.config-hash"}}' "$c")" = "${want:-$have}" ] || die "$c still runs another compose config"
        record "browser-$svc" "$h"
        CHANGED=$((CHANGED + 1))
        say "    $c restarted (started $(docker inspect -f '{{.State.StartedAt}}' "$c" | cut -c1-19)), healthy, on sources sha ${h:0:12}"
        if [ "$svc" = bridge ]; then
            out="$(sr compare "$WORK/sessions.json" 60 2>&1)" || { say "      $out"; die "the bridge came back without the pods it had"; }
            say "      $out"
            mcp_left=0
            for i in $mcp_before; do kill -0 "$i" 2>/dev/null && mcp_left=$((mcp_left + 1)); done
            say "      $mcp_left of $(echo "$mcp_before" | grep -c . || true) running stdio MCP server(s) (chats' and the LAN gateway's) still up; each reaches the new bridge on its next call"
            out="$(sr mcp-check "$BDIR/bridge/mcp.mjs" 2>&1)" || { say "      $out"; die "a new MCP client cannot reach the bridge"; }
            say "      $out"
        fi
    done
    # The per-chat pods, one at a time, each once idle (the bridge's POST /api/pod/restart).
    wanted browser-pods || return 0
    npods="$(docker ps -q --filter label=happy-browser.pod=1 --filter label=happy-browser.project=happy-browser --filter label=happy-browser.role=controller | wc -l | tr -d ' ')"
    [ "$npods" != 0 ] || npods="$(docker ps -q --filter label=happy-browser.pod=1 --filter label=happy-browser.project=happy-browser | wc -l | tr -d ' ')"
    if [ "$npods" = 0 ]; then say "  per-chat pods: none running"; return 0; fi
    sr pods > "$WORK/pods" 2>&1 || { sed 's/^/    /' "$WORK/pods"; die "listing the pods failed"; }
    if [ "$BROWSER_RESTART" = changed ]; then
        say "  per-chat pods: not restarted (BROWSER_RESTART=changed); each new pod starts on the checkout's files"
        return 0
    fi
    while read -r slot pstate pchat; do
        wanted_pod "$slot" || continue
        if [ "$launcher_ok" = 0 ]; then notready "browser-pod-$slot" "the launcher is not on this code yet (it was not restarted), so it cannot restart the pod in place"; continue; fi
        case "$pstate" in
            assigned) label="slot $slot (chat $pchat…)" ;;
            ready) label="slot $slot (a spare)" ;;
            *) notready "browser-pod-$slot" "the pod is $pstate (neither in use nor a ready spare)"; continue ;;
        esac
        if [ "$CONFIRM" != 1 ]; then
            if [ "$pstate" = ready ]; then say "  pod $label: would replace it with a new spare on this code"
            else say "  pod $label: would restart it once idle (no browser call, approval or takeover pending, no live view open; waits up to ${BROWSER_WAIT} s, else NOT READY: busy, retried at the end), keeping its name, chat, agent instance id, profile and login, its session id and its tabs; then checks the same session and tabs"; fi
            CHANGED=$((CHANGED + 1)); continue
        fi
        rc=0; out="$(sr pod-restart "$slot" "$BROWSER_WAIT" $([ "$FORCE" = 1 ] && echo force) 2>&1)" || rc=$?
        case "$rc" in
            0) say "  pod $out"; CHANGED=$((CHANGED + 1)) ;;
            3) notready "browser-pod-$slot" "$out; left running" ;;
            4) notready "browser-pod-$slot" "$out (the bridge is not on this code yet)" ;;
            *) say "  pod $out"; die "restarting the pod in slot $slot failed" ;;
        esac
    done < "$WORK/pods"
}

check_browser_svc() {
    local svc c h rec changed why drift want have health started st=OK note=""
    svc="$(browser_svc_of "$1")"
    c="happy-browser-$svc-1"
    docker inspect "$c" >/dev/null 2>&1 || { ready "$1" - - "no container" "NOT READY" "no $c (make browser-up)"; return; }
    browser_state "$svc" "$c"
    health="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$c")"
    started="$(docker_epoch "$c")"
    case "$health" in healthy|running) ;; *) st="NOT READY"; note="container $health" ;; esac
    if [ "$st" = OK ]; then
        if [ "$changed" = 1 ]; then st="NOT READY"; note="$why"
        elif [ "$drift" = 1 ]; then st="NOT READY"; note="compose config changed (container ${have:0:12}, compose now ${want:0:12})"
        elif ! fresh "$started"; then st="NOT READY"; note="$STALE"; fi
    fi
    ready "$1" "src ${h:0:12}" "$(iso "$started")" "$health" "$st" "$note"
}

check_browser_pods() {
    local slot pstate pchat c started lstart st note any=0
    browser_running || { ready "$1" - - "no bridge" "NOT READY" "the browser stack is not running"; return; }
    sr pods > "$WORK/pods" 2>&1 || { ready "$1" - - "?" "NOT READY" "listing the pods failed: $(head -1 "$WORK/pods")"; return; }
    lstart="$(docker_epoch happy-browser-launcher-1 2>/dev/null || echo 0)"
    while read -r slot pstate pchat; do
        any=1; st=OK; note=""
        c="$(docker ps -q --filter label=happy-browser.pod=1 --filter label=happy-browser.project=happy-browser --filter "name=pod-$slot-controller" | head -1)"
        started=""; [ -z "$c" ] || started="$(docker_epoch "$c")"
        case "$pstate" in
            assigned) note="chat $pchat…" ;;
            ready) note="a spare" ;;
            *) st="NOT READY"; note="pod is $pstate" ;;
        esac
        if [ "$st" = OK ]; then
            if [ -z "$started" ]; then st="NOT READY"; note="$note; no controller container"
            elif [ "$started" -lt "$lstart" ]; then st="NOT READY"; note="$note; started before the launcher now running (older pod templates)"
            elif ! fresh "$started"; then st="NOT READY"; note="$note; $STALE"; fi
        fi
        ready "browser-pod-$slot" "launcher $(iso "$lstart" | cut -c6-16)" "$(iso "$started")" "$pstate" "$st" "$note"
    done < "$WORK/pods"
    [ "$any" = 1 ] || ready "$1" - - "none running" OK "no per-chat pod running"
}

# --- the long-lived stdio MCP servers (the Happy Agent's, agentgateway's) ----------------------
# Children of a parent that starts them again: SIGTERM once idle (stack-restart.mjs stdio-mcps),
# never a kill. Chats' own stdio servers go with their chat (the relaunch step).
restart_stdio_mcps() {
    local pieces="" s b r c line rc=0 piece why
    while read -r s b r c; do
        [ "$r" = stdio_mcps ] && wanted "$s" || continue
        # The Happy Agent restarted just now (restart_agent, earlier in the registry): its children are new.
        case "$s" in agent-*) if [ "$HAG_RESTARTED" = 1 ]; then say "  $s: $([ "$CONFIRM" = 1 ] && echo 'new' || echo 'would be new') with the happy-agent restart"; continue; fi ;; esac
        pieces="${pieces:+$pieces,}$s"
    done < "$WORK/rows"
    [ -n "$pieces" ] || return 0
    say "  stdio MCP servers ($pieces):"
    sr stdio-mcps "$BROWSER_RESTART" "$pieces" "$([ "$CONFIRM" = 1 ] && echo "$BROWSER_WAIT" || echo plan)" "$([ "$FORCE" = 1 ] && echo force)" \
        > "$WORK/stdio.out" 2>&1 || rc=$?
    while IFS= read -r line; do
        case "$line" in
            "@@notready "*) line="${line#@@notready }"; piece="${line%% *}"; why="${line#* }"; notready "$piece" "$why" ;;
            *": stopped pid "*) say "    $line"; CHANGED=$((CHANGED + 1)) ;;
            *": would SIGTERM "*) say "    $line"; CHANGED=$((CHANGED + 1)) ;;
            *) say "    $line" ;;
        esac
    done < "$WORK/stdio.out"
    [ "$rc" = 0 ] || [ "$rc" = 3 ] || die "restarting the stdio MCP servers failed"
}

check_stdio_mcp() {
    local line piece code started health st note
    sr stdio-mcps-check "$1" > "$WORK/stdio.check" 2>&1 || { ready "$1" - - "?" "NOT READY" "$(head -1 "$WORK/stdio.check")"; return; }
    while IFS="$(printf '\t')" read -r piece code started health st note; do
        if [ "$started" = - ]; then ready "$piece" "$code" - "$health" "$st" "$note"; continue; fi
        [ "$st" != OK ] || fresh "$started" || { st="NOT READY"; note="$STALE"; }
        ready "$piece" "$code" "$(iso "$started")" "$health" "$st" "$note"
    done < "$WORK/stdio.check"
}

# --- vaultwarden (standalone container, the vault the filler reads) -----------------------------
VW_URL="http://127.0.0.1:8222/alive"
restart_vaultwarden() {
    local before after i
    docker inspect vaultwarden >/dev/null 2>&1 || { notready vaultwarden "no vaultwarden container"; return 0; }
    before="$(docker inspect -f '{{.State.StartedAt}}' vaultwarden)"
    if [ "$CONFIRM" != 1 ]; then
        say "  vaultwarden: would run docker restart -t 30 vaultwarden (up since ${before:0:19}), then wait for GET /alive and a new start time"
        CHANGED=$((CHANGED + 1)); return 0
    fi
    docker restart -t 30 vaultwarden >/dev/null
    for i in $(seq 1 60); do http_ok "$VW_URL" 3 && break; sleep 2; done
    after="$(docker inspect -f '{{.State.StartedAt}}' vaultwarden)"
    [ "$after" != "$before" ] || die "vaultwarden did not restart (still started $before)"
    http_ok "$VW_URL" 3 || die "vaultwarden: GET /alive failed 120 s after its restart"
    CHANGED=$((CHANGED + 1))
    say "  vaultwarden: restarted (started ${after:0:19}), GET /alive ok"
}
check_vaultwarden() {
    local started h st=OK note
    docker inspect vaultwarden >/dev/null 2>&1 || { ready "$1" - - "no container" "NOT READY" "no vaultwarden container"; return; }
    started="$(docker_epoch vaultwarden)"
    if http_ok "$VW_URL" 3; then h="GET /alive ok"; note="$(docker inspect -f '{{.Config.Image}}' vaultwarden | cut -d@ -f1)"; else h="GET /alive failed"; st="NOT READY"; note="not answering"; fi
    [ "$st" != OK ] || fresh "$started" || { st="NOT READY"; note="$STALE"; }
    ready "$1" "$(docker inspect -f '{{.Config.Image}}' vaultwarden | cut -d@ -f1 | sed 's/.*://')" "$(iso "$started")" "$h" "$st" "$note"
}

# --- agentgateway: not ours and out of scope for update-all (never restarted; only reported, as
# external, by check_external). Its stdio children run this repo's MCP servers and are restarted
# as gateway-browser-mcp / gateway-vault-mcp (restart_stdio_mcps). Ports: 127.0.0.1:8903 and
# 192.168.2.72:8904 (the LAN gateway the nodes' gateway clients use).
ag_ports() { # the expected ports not listening
    local p miss=""
    for p in 127.0.0.1:8903 192.168.2.72:8904; do ss -ltnH 2>/dev/null | awk '{print $4}' | grep -qxF "$p" || miss="$miss $p"; done
    echo $miss
}

# --- happy-filler (its own account, a reviewed release in /srv/happy-filler; never installed here)
# The gate: the installed release must hold the filler code this checkout has. If not, it is NOT
# READY with the exact install command for a person to run after review; nothing is installed.
FILLER_PATH=browser-stack/browser/filler
FILLER_URL=http://127.0.0.1:6091/healthz
filler_state() { # sets frel fhead fdiff (empty: the same code)
    frel="$(cat /srv/happy-filler/current/COMMIT 2>/dev/null || true)"
    fhead="$(git -C "$SRC" rev-parse HEAD)"
    fdiff=""
    if [ -z "$frel" ]; then fdiff="no installed release (/srv/happy-filler/current/COMMIT)"
    elif ! git -C "$SRC" cat-file -e "$frel^{commit}" 2>/dev/null; then fdiff="the installed release ${frel:0:12} is not in this checkout"
    elif ! git -C "$SRC" diff --quiet "$frel" "$fhead" -- "$FILLER_PATH"; then fdiff="$FILLER_PATH changed between the installed release ${frel:0:12} and HEAD ${fhead:0:12}"; fi
    if [ -n "$(git -C "$SRC" status --porcelain -- "$FILLER_PATH")" ]; then
        fdiff="${fdiff:+$fdiff; }$FILLER_PATH has uncommitted changes (commit them first)"
    fi
}
filler_cmd() { echo "su - happy-filler; make -C $SELFHOST filler-install COMMIT=$fhead   (after reviewing git diff ${frel:-<none>} $fhead -- $FILLER_PATH)"; }
restart_filler_gate() {
    local frel fhead fdiff
    filler_state
    if [ -n "$fdiff" ]; then notready happy-filler "review gate: $fdiff; install it by hand: $(filler_cmd)"; return 0; fi
    if http_ok "$FILLER_URL" 3; then say "  happy-filler: release ${frel:0:12} has this checkout's filler code; GET /healthz ok (nothing to install)"
    else notready happy-filler "GET $FILLER_URL failed (release ${frel:0:12}); see make filler-status"; fi
}
check_filler() {
    local frel fhead fdiff h st=OK note="" body pid started=""
    filler_state
    body="$(curl -fsS --max-time 3 "$FILLER_URL" 2>/dev/null || true)"
    case "$body" in *'"ok":true'*'"unlocked":true'*) h="/healthz ok, unlocked" ;; *'"ok":true'*) h="/healthz ok, LOCKED"; st="NOT READY"; note="locked: make filler-up as happy-filler" ;; *) h="/healthz failed"; st="NOT READY"; note="not answering" ;; esac
    pid="$(ss -ltnpH '( sport = :6091 )' 2>/dev/null | sed -n 's/.*pid=\([0-9]*\).*/\1/p' | head -1)"
    [ -z "$pid" ] || started="$(pid_epoch "$pid" || true)"
    if [ -n "$fdiff" ]; then st="NOT READY"; note="$fdiff; $(filler_cmd)"; fi
    [ -n "$note" ] || note="release ${frel:0:12} = HEAD for $FILLER_PATH"
    ready "$1" "${frel:0:12}" "$(iso "$started")" "$h" "$st" "$note"
}

# ============================================================================================
# A Mac node: the voice jobs.
# ============================================================================================
voice_label() { case "$1" in voice-livekit) echo com.happy.livekit ;; *) echo "com.happy.$1" ;; esac; }
mac_snapshot() {
    local cur="$HOME/happy-hive/current" stamp
    [ -d "$cur" ] || die "$cur missing: run make hive-rollout first"
    SNAP="$(cd "$cur" && pwd -P)"
    stamp="$(stamp_in "$SNAP")"
    if [ -n "$EXPECT" ] && [ "$stamp" != "$EXPECT" ]; then
        [ "$CONFIRM" = 1 ] && [ "$MODE" = restart ] && die "~/happy-hive/current is ${stamp:-unstamped}, not $EXPECT: run the rollout first"
        [ "$MODE" = restart ] && say "  dry run ahead of the rollout: current is ${stamp:-unstamped}; the jobs are compared with that until $EXPECT is installed"
    fi
    [ -f "$SNAP/.hive/done" ] || die "$SNAP is not a finished hive build"
}
pl_json() { plutil -extract "$2" json -o - "$1" 2>/dev/null | sed 's#\\/#/#g'; }
pl_raw() { plutil -extract "$2" raw -o - "$1" 2>/dev/null || true; }
job_pid() { { launchctl print "gui/$(id -u)/$1" 2>/dev/null || true; } | sed -n 's/^[[:space:]]*pid = \([0-9][0-9]*\)$/\1/p' | head -1; }
# voice_job LABEL PLIST: sets n arg0 arg1 suffix run_root py srcs env_repo env_venv from the plist.
voice_job() {
    local label="$1" plist="$2"
    n=0; while plutil -extract "ProgramArguments.$n" raw -o - "$plist" >/dev/null 2>&1; do n=$((n + 1)); done
    arg0="$(pl_raw "$plist" ProgramArguments.0)"
    arg1="$(pl_raw "$plist" ProgramArguments.1)"
    env_repo=""; env_venv=""; py=""
    case "$label" in
        com.happy.livekit)
            suffix=selfhost/mac-voice/livekit.yaml
            [ "$n" = 3 ] && [ "$arg1" = --config ] || die "$label: ProgramArguments is $(pl_json "$plist" ProgramArguments), not <livekit-server> --config <yaml>; refusing"
            run_root="$(pl_raw "$plist" ProgramArguments.2)"; srcs="$suffix" ;;
        com.happy.voice-stt|com.happy.voice-tts)
            suffix="selfhost/mac-voice/${label#com.happy.voice-}_server.py"
            [ "$n" = 2 ] || die "$label: ProgramArguments is $(pl_json "$plist" ProgramArguments), not <python> <server.py>; refusing"
            run_root="$arg1"; py="$arg0"; srcs="$suffix selfhost/mac-voice/requirements.txt" ;;
        com.happy.voice-agent)
            suffix=selfhost/mac-voice/agent/run-agent.sh
            [ "$n" = 2 ] && [ "$arg0" = /bin/sh ] || die "$label: ProgramArguments is $(pl_json "$plist" ProgramArguments), not /bin/sh <run-agent.sh>; refusing"
            run_root="$arg1"; srcs="$suffix packages/happy-voice-agent/agent.py packages/happy-voice-agent/happy_voice packages/happy-voice-agent/requirements.txt"
            env_repo="$(pl_raw "$plist" EnvironmentVariables.HAPPY_REPO)"
            env_venv="$(pl_raw "$plist" EnvironmentVariables.VOICE_AGENT_VENV)" ;;
    esac
    case "$run_root" in */"$suffix") run_root="${run_root%/"$suffix"}" ;; *) die "$label runs $run_root, not <repo>/$suffix; refusing to guess" ;; esac
    [ "$label" != com.happy.voice-agent ] || [ -z "$env_repo" ] || [ "$env_repo" = "$run_root" ] \
        || die "$label: HAPPY_REPO=$env_repo but it runs $run_root/$suffix; refusing to guess"
    if [ "$label" = com.happy.voice-agent ]; then
        py="${env_venv:-$run_root/packages/happy-voice-agent/.venv}/bin/python"
        env_venv="${env_venv:-$run_root/packages/happy-voice-agent/.venv}"
    fi
}
voice_url() { # voice_url LABEL PLIST ROOT: its HTTP check
    local port
    case "$1" in
        com.happy.livekit) echo "http://127.0.0.1:$(sed -n 's/^port: *\([0-9]*\).*/\1/p' "$3/selfhost/mac-voice/livekit.yaml" | head -1)/" ;;
        com.happy.voice-stt) port="$(pl_raw "$2" EnvironmentVariables.STT_PORT)"; echo "http://127.0.0.1:${port:-8090}/health" ;;
        com.happy.voice-tts) port="$(pl_raw "$2" EnvironmentVariables.TTS_PORT)"; echo "http://127.0.0.1:${port:-8880}/health" ;;
        com.happy.voice-agent) echo "http://127.0.0.1:8791/" ;;
    esac
}

# voice_gate: wait (bounded: HIVE_VOICE_WAIT s, default HIVE_BROWSER_WAIT) until no voice call is in
# progress (a LiveKit room with a participant: mac-voice/agent/active-calls.py with the agent's
# venv; secrets stay in agent.env). 1: still busy, every voice piece NOT READY and left running.
voice_gate() {
    local wait="${HIVE_VOICE_WAIT:-$BROWSER_WAIT}" n i py plist err name
    plist="$HOME/Library/LaunchAgents/com.happy.voice-agent.plist"
    [ -f "$plist" ] || return 0
    ( voice_job com.happy.voice-agent "$plist"; echo "$py" ) > "$WORK/voice-py" || return 0
    py="$(tail -1 "$WORK/voice-py")"
    if [ "$CONFIRM" != 1 ]; then
        say "    first: wait until no voice call is in progress (up to ${wait} s$([ "$FORCE" = 1 ] && echo '; FORCE=1: not waiting'), else every voice job NOT READY: busy, retried at the end)"
        return 0
    fi
    [ "$FORCE" != 1 ] || { say "    FORCE=1: not waiting for the voice calls to end"; return 0; }
    for i in $(seq 0 3 "$wait"); do
        err=""
        n="$("$py" -I "$SNAP/selfhost/mac-voice/agent/active-calls.py" 2>"$WORK/calls.err" < /dev/null)" || { err="$(head -1 "$WORK/calls.err")"; n=""; }
        if [ -z "$n" ] && [ -z "$(job_pid com.happy.livekit)" ]; then say "    livekit is not running: no call can be in progress"; return 0; fi
        [ "$n" != 0 ] || { say "    no voice call in progress"; return 0; }
        sleep 3
    done
    for name in voice-livekit voice-stt voice-tts voice-agent; do
        wanted "$name" || continue
        if [ -n "$n" ]; then notready "$name" "busy: $n voice call(s) in progress after ${wait} s; left running"
        else notready "$name" "cannot tell whether a voice call is in progress ($err); left running"; fi
    done
    return 1
}

restart_mac_voice() {
    local uv done_venvs="" name label plist want_args wd req_old req_new h_old h_new diffs old_pid pid ok i health url need_req
    local n arg0 arg1 suffix run_root py srcs env_repo env_venv
    local DOMAIN="gui/$(id -u)"
    mac_snapshot
    say "  voice jobs: every one repointed to the snapshot $SNAP and restarted (the venvs stay in place)"
    voice_gate || return 0
    for name in voice-livekit voice-stt voice-tts voice-agent; do
        wanted "$name" || continue
        label="$(voice_label "$name")"
        plist="$HOME/Library/LaunchAgents/$label.plist"
        [ -f "$plist" ] || { notready "$name" "$label is not installed (no $plist; selfhost/mac-voice installs it)"; continue; }
        voice_job "$label" "$plist"
        # The snapshot's file list, summed in both dirs: a file only the running dir has (an
        # untracked experiment) does not count.
        # shellcheck disable=SC2086
        list_files "$SNAP" $srcs > "$WORK/$label.files"
        file_sums "$run_root" < "$WORK/$label.files" > "$WORK/$label.old"
        file_sums "$SNAP" < "$WORK/$label.files" > "$WORK/$label.new"
        h_old="$(sha_stdin < "$WORK/$label.old")"; h_new="$(sha_stdin < "$WORK/$label.new")"
        old_pid="$(job_pid "$label")"
        # Always onto the snapshot and restarted, whether or not its code changed.
        if [ "$h_old" = "$h_new" ]; then diffs="none (the same code)"; else diffs="$(differing "$WORK/$label.old" "$WORK/$label.new")"; fi
        say "  $label: runs $run_root (pid ${old_pid:-none}); changed in the snapshot: $diffs"
        [ "$label" = com.happy.livekit ] || [ -x "$py" ] || die "$label: its python $py is missing"
        [ "$label" != com.happy.livekit ] || [ -x "$arg0" ] || die "$label: $arg0 is missing"
        wd="$SNAP/selfhost/mac-voice"
        case "$label" in
            com.happy.livekit) want_args="[\"$arg0\",\"--config\",\"$SNAP/$suffix\"]" ;;
            com.happy.voice-stt|com.happy.voice-tts) want_args="[\"$py\",\"$SNAP/$suffix\"]" ;;
            com.happy.voice-agent) want_args="[\"/bin/sh\",\"$SNAP/$suffix\"]"; wd="$SNAP/packages/happy-voice-agent" ;;
        esac
        req_old=""; req_new=""
        case "$label" in
            com.happy.voice-stt|com.happy.voice-tts) req_new="$SNAP/selfhost/mac-voice/requirements.txt"; req_old="$run_root/selfhost/mac-voice/requirements.txt" ;;
            com.happy.voice-agent) req_new="$SNAP/packages/happy-voice-agent/requirements.txt"; req_old="$run_root/packages/happy-voice-agent/requirements.txt" ;;
        esac
        need_req=0
        if [ -n "$req_new" ] && ! cmp -s "$req_old" "$req_new"; then
            in_list "$py" "$done_venvs" || need_req=1
        fi
        if [ "$CONFIRM" != 1 ]; then
            say "    would back up $plist to $TRASH/ and set ProgramArguments to $want_args, WorkingDirectory to $wd$([ "$label" = com.happy.voice-agent ] && echo ", HAPPY_REPO to $SNAP, VOICE_AGENT_VENV to $env_venv")"
            [ "$need_req" = 1 ] && say "    would install $req_new into $(dirname "$(dirname "$py")") with uv (requirements.txt changed)"
            say "    would run: launchctl bootout $DOMAIN/$label; launchctl bootstrap $DOMAIN $plist$([ "$label" = com.happy.voice-agent ] && echo '   (drops a voice call in progress)')"
            say "    would check: a new pid on $SNAP, healthy, still up 20 s later"
            [ "$need_req" = 1 ] && done_venvs="$done_venvs $py"
            CHANGED=$((CHANGED + 1))
            continue
        fi
        if [ "$need_req" = 1 ]; then
            uv="$(command -v uv 2>/dev/null || true)"; [ -n "$uv" ] || uv="$HOME/.local/bin/uv"
            if [ ! -x "$uv" ]; then
                notready "$name" "its requirements.txt changed and uv is not installed, so its venv cannot take the snapshot (install uv: brew install uv); left running"
                continue
            fi
            say "    installing $req_new into $(dirname "$(dirname "$py")") with uv"
            "$uv" pip install --quiet --python "$py" -r "$req_new" </dev/null 2>&1 | sed 's/^/      /' \
                || die "$label: uv pip install failed (nothing restarted)"
            done_venvs="$done_venvs $py"
        fi
        backup "$plist"
        cp -p "$plist" "$plist.hive-tmp"
        plutil -replace ProgramArguments -json "$want_args" "$plist.hive-tmp"
        plutil -replace WorkingDirectory -string "$wd" "$plist.hive-tmp"
        if [ "$label" = com.happy.voice-agent ]; then
            plutil -replace EnvironmentVariables.HAPPY_REPO -string "$SNAP" "$plist.hive-tmp"
            plutil -replace EnvironmentVariables.VOICE_AGENT_VENV -string "$env_venv" "$plist.hive-tmp"
        fi
        plutil -lint "$plist.hive-tmp" >/dev/null
        [ "$(pl_json "$plist.hive-tmp" ProgramArguments)" = "$want_args" ] && [ "$(pl_raw "$plist.hive-tmp" WorkingDirectory)" = "$wd" ] \
            || { mv "$plist.hive-tmp" "$TRASH/$label.plist.rejected"; die "$label: the plist rewrite came out as $(pl_json "$TRASH/$label.plist.rejected" ProgramArguments); the plist is unchanged"; }
        mv "$plist.hive-tmp" "$plist"
        say "    set ProgramArguments to $want_args, WorkingDirectory to $wd"
        launchctl bootout "$DOMAIN/$label" 2>/dev/null || true
        for i in $(seq 1 30); do [ -n "$old_pid" ] && kill -0 "$old_pid" 2>/dev/null || break; sleep 1; done
        [ -z "$old_pid" ] || ! kill -0 "$old_pid" 2>/dev/null || die "$label: pid $old_pid still running 30 s after bootout"
        ok=0
        for i in 1 2 3 4 5; do launchctl bootstrap "$DOMAIN" "$plist" 2>/dev/null && { ok=1; break; }; sleep 2; done
        [ "$ok" = 1 ] || die "$label: launchctl bootstrap failed 5 times (the old plist is in $TRASH/)"
        # Health: an HTTP check where the job has one, then the pid must be new, on the snapshot, and stay up.
        url="$(voice_url "$label" "$plist" "$SNAP")"
        [ "$label" != com.happy.voice-agent ] || url=""
        pid=""; health=""
        for i in $(seq 1 90); do
            sleep 2
            pid="$(job_pid "$label")"
            [ -n "$pid" ] && [ "$pid" != "$old_pid" ] || continue
            [ -z "$url" ] && break
            curl -fsS --max-time 3 -o /dev/null "$url" 2>/dev/null && { health=ok; break; }
        done
        [ -n "$pid" ] && [ "$pid" != "$old_pid" ] || die "$label: no new pid 180 s after bootstrap (see its log: $(pl_raw "$plist" StandardErrorPath))"
        [ -z "$url" ] || [ "$health" = ok ] || die "$label: GET $url failed for 180 s after the restart (see $(pl_raw "$plist" StandardErrorPath))"
        sleep 20
        [ "$(job_pid "$label")" = "$pid" ] || die "$label: pid $pid did not stay up 20 s (now $(job_pid "$label"); see $(pl_raw "$plist" StandardErrorPath))"
        [ -z "$url" ] || curl -fsS --max-time 3 -o /dev/null "$url" || die "$label: GET $url failed 20 s after the restart"
        if [ "$label" = com.happy.voice-agent ]; then
            [ "$(lsof -a -p "$pid" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p')" = "$wd" ] || die "$label: pid $pid does not run in $wd"
        else
            ps -o args= -p "$pid" | grep -qF "$SNAP/" || die "$label: pid $pid runs $(ps -o args= -p "$pid" | cut -c1-160), not the snapshot"
        fi
        CHANGED=$((CHANGED + 1))
        say "    $label: pid $pid (was ${old_pid:-none}) on $SNAP, ${url:+GET $url ok, }still up 20 s later"
    done
}

check_voice() {
    local label plist pid started url st=OK note="" health want
    local n arg0 arg1 suffix run_root py srcs env_repo env_venv
    mac_snapshot
    want="$HOME/happy-hive/${EXPECT:-$(basename "$SNAP")}"
    label="$(voice_label "$1")"
    plist="$HOME/Library/LaunchAgents/$label.plist"
    [ -f "$plist" ] || { ready "$1" - - "not installed" "NOT READY" "no $plist"; return; }
    voice_job "$label" "$plist"
    pid="$(job_pid "$label")"
    [ -n "$pid" ] || { ready "$1" "$(basename "$run_root")" - "not running" "NOT READY" "$label has no pid"; return; }
    started="$(pid_epoch "$pid" || true)"
    url="$(voice_url "$label" "$plist" "$run_root")"
    if http_ok "$url" 3; then health="pid $pid, GET ${url#http://127.0.0.1} ok"; else health="pid $pid, GET ${url#http://127.0.0.1} failed"; st="NOT READY"; note="its HTTP check failed"; fi
    if [ "$st" = OK ]; then
        if [ "$run_root" != "$(cd "$want" 2>/dev/null && pwd -P || echo "$want")" ]; then st="NOT READY"; note="runs $run_root, not the snapshot $want"
        elif ! fresh "$started"; then st="NOT READY"; note="$STALE"
        else note="$label"; fi
    fi
    ready "$1" "$(basename "$run_root")" "$(iso "$started")" "$health" "$st" "$note"
}

# ============================================================================================
# A node: the MCP gateway client (browser-stack/client + identity), installed from the snapshot.
# The agent spawns it per chat session (node mcp-gateway-client.mjs --url http://<gateway>/{browser,vault}/mcp),
# so a running one keeps its code until its session ends; the next session gets the new copy.
# ============================================================================================
GW_DIR="$HOME/.local/share/browser-stack"
GW_URL="${HIVE_GATEWAY_URL:-http://192.168.2.72:8904}"
gw_node() { # the node the agent runs the client with
    local n
    n="$({ ps -axo args= 2>/dev/null || true; } | awk '/mcp-gateway-client\.mjs/ && $1 !~ /awk/ {print $1; exit}')"
    [ -n "$n" ] && [ -x "$n" ] && { echo "$n"; return; }
    for n in "$(command -v node 2>/dev/null || true)" /opt/homebrew/bin/node "$HOME/happy/.node/bin/node"; do
        [ -n "$n" ] && [ -x "$n" ] && { echo "$n"; return; }
    done
    return 1
}
gw_files() { # gw_files ROOT: "<sum>  <path>" for client/ and identity/ minus client/test
    local d f
    for d in client identity; do
        [ -d "$1/$d" ] || continue
        (cd "$1" && find "$d" -type f ! -path 'client/test/*' | LC_ALL=C sort) | while read -r f; do
            printf '%s  %s\n' "$(sha_file "$1/$f")" "$f"
        done
    done
}
gw_running() { { ps -axo pid=,args= 2>/dev/null || true; } | awk '/mcp-gateway-client\.mjs/ && $2 !~ /awk/ {print $1}' | tr '\n' ' ' | sed 's/ *$//'; }
gw_probe() { # gw_probe: sets probe_out, returns its exit
    local n p="$GW_DIR/client/probe.mjs"
    [ -f "$p" ] || p="$SNAP/browser-stack/client/probe.mjs"
    [ -f "$p" ] || { probe_out="no probe.mjs (the snapshot predates it)"; return 2; }
    n="$(gw_node)" || { probe_out="no node binary"; return 1; }
    probe_out="$("$n" "$p" "$GW_DIR/client/mcp-gateway-client.mjs" "$GW_URL" < /dev/null 2>&1 | tr '\n' ';' | sed 's/;$//')"
    case "$probe_out" in *FAIL*|'') return 1 ;; esac
    return 0
}
restart_gateway_client() {
    local diffs probe_out rc
    mac_snapshot
    [ -f "$SNAP/browser-stack/client/mcp-gateway-client.mjs" ] || { notready mcp-gateway-client "$SNAP has no browser-stack/client"; return; }
    gw_files "$SNAP/browser-stack" > "$WORK/gw.new"
    gw_files "$GW_DIR" > "$WORK/gw.old"
    diffs="$(differing "$WORK/gw.old" "$WORK/gw.new")"
    if [ "$CONFIRM" != 1 ]; then
        if [ -n "$diffs" ]; then say "  would install the MCP gateway client from $SNAP into $GW_DIR/{client,identity} (old copy to $TRASH): $diffs"
        else say "  would install the MCP gateway client from $SNAP into $GW_DIR (same files as installed), then probe $GW_URL"; fi
        CHANGED=$((CHANGED + 1))
        return
    fi
    if [ -n "$diffs" ]; then
        mkdir -p "$TRASH"
        [ ! -d "$GW_DIR/client" ] || mv "$GW_DIR/client" "$TRASH/browser-stack-client"
        [ ! -d "$GW_DIR/identity" ] || mv "$GW_DIR/identity" "$TRASH/browser-stack-identity"
        printf '%s: make hive-services replaced %s/{client,identity} with %s/browser-stack/{client,identity} (differing: %s)\n' \
            "$(date)" "$GW_DIR" "$SNAP" "$diffs" >> "$TRASH/NOTE.txt"
    fi
    mkdir -p "$GW_DIR/client" "$GW_DIR/identity"
    (cd "$SNAP/browser-stack" && find client identity -type f ! -path 'client/test/*') | while read -r f; do
        cp -p "$SNAP/browser-stack/$f" "$GW_DIR/$f"
    done
    gw_files "$GW_DIR" > "$WORK/gw.now"
    cmp -s "$WORK/gw.now" "$WORK/gw.new" || die "the MCP gateway client in $GW_DIR differs from $SNAP after the install"
    record mcp-gateway-client "$(sha_file "$WORK/gw.new")"
    CHANGED=$((CHANGED + 1))
    rc=0; gw_probe || rc=$?
    if [ "$rc" = 0 ]; then say "    mcp-gateway-client: installed from $SNAP${diffs:+ (changed: $diffs)}; probe $GW_URL: $probe_out"
    else notready mcp-gateway-client "installed, but the probe of $GW_URL failed: $probe_out"; fi
}
check_gateway_client() {
    local st=OK note probe_out rc running started="" p code
    if [ ! -f "$GW_DIR/client/mcp-gateway-client.mjs" ]; then ready "$1" - - "not installed" "NOT READY" "no $GW_DIR/client"; return; fi
    mac_snapshot
    gw_files "$SNAP/browser-stack" > "$WORK/gw.new"
    gw_files "$GW_DIR" > "$WORK/gw.old"
    code="$(recorded_hash mcp-gateway-client | cut -c1-12)"
    started="$(stat -c %Y "$GW_DIR/client/mcp-gateway-client.mjs" 2>/dev/null || stat -f %m "$GW_DIR/client/mcp-gateway-client.mjs")"
    rc=0; gw_probe || rc=$?
    running="$(gw_running)"
    if ! cmp -s "$WORK/gw.old" "$WORK/gw.new"; then st="NOT READY"; note="differs from the snapshot: $(differing "$WORK/gw.old" "$WORK/gw.new")"
    elif [ "$rc" = 1 ]; then st="NOT READY"; note="the probe failed"
    else note="${running:+running pids $running (per session; the next session runs the installed copy)}"; [ "$rc" = 2 ] && note="the snapshot has no probe.mjs yet${note:+; $note}"; fi
    ready "$1" "${code:-$(basename "$SNAP")}" "$(iso "$started")" "probe $GW_URL: ${probe_out}" "$st" "$note"
}

# ============================================================================================
# Every host: the Happy Agent daemon (packages/happy-agent, built on the hive by make
# agent-build-all into packages/happy-agent/packages/happy-agent/dist/bin, not in the snapshot).
# hive.sh passes that dir (HIVE_AGENT_DIST), each target's sha256 and VERSION. Where it runs is
# read, never assumed: the hive, container happy-agent (its command names the binary, bind-mounted
# from ~/opt/happy-agent); a Linux node, the user unit happy-agent.service (ExecStart); a Mac, the
# launchd job com.happy.agent-daemon (ProgramArguments).
# Restart, every run: `happy-agent drain` (no new work is admitted; it waits for running turns),
# bounded by HIVE_AGENT_WAIT s; the built binary is copied in (scp from the hive on a node), its
# sha256, -v and (Mac) signature checked, the old one moved to ~/happy/trash/<ts>_happy-agent/
# with a NOTE; then the daemon is restarted: the hive by selfhost/happy-agent/run-container.sh
# (--init, --pid host; the old container is kept, renamed), a Linux node by systemctl --user
# restart, a Mac by launchctl kickstart -k. Still busy at the deadline: NOT READY (update-all
# retries it), and as a draining daemon takes no new work, a detached finisher restarts it as
# soon as it is drained (at most HIVE_AGENT_FINISH s; log ~/happy-hive/services/happy-agent-finisher.log).
# FORCE=1: no drain wait (the daemon's own SIGTERM shutdown still drains what it can).
# Check: -v is VERSION and the installed file is the build, status reports it running (within
# 60 s of a restart), the process started after the run began and runs the installed file, on the
# hive HostConfig.Init true and PidMode host, every TCP port it listens on answers HTTP (401 is
# fine: unauthenticated), and its stdio children (vault-mcp, bridge mcp.mjs, the gateway clients,
# tailcat) are back: the kinds running before its last restart here.
# ============================================================================================
HAG_VERSION="${HIVE_AGENT_VERSION:-}"
HAG_DIST="${HIVE_AGENT_DIST:-}"
HAG_WAIT="${HIVE_AGENT_WAIT:-120}"
HAG_FINISH="${HIVE_AGENT_FINISH:-7200}"
HAG_HIVE="${HIVE_HIVE_HOST:-prep-ml}"
HAG_LABEL=com.happy.agent-daemon
HAG_PLIST="$HOME/Library/LaunchAgents/$HAG_LABEL.plist"
HAG_TRASH="$HOME/happy/trash/${TS}_happy-agent"
HAG_RESTARTED=0
case "$HAG_WAIT" in ''|*[!0-9]*) die "HIVE_AGENT_WAIT must be a number of seconds" ;; esac
hag_target() { case "$OS-$(uname -m)" in Darwin-arm64) echo darwin-arm64 ;; Linux-x86_64) echo linux-x64 ;; *) echo "unsupported-$OS-$(uname -m)" ;; esac; }
hag_pick() { # sets HAG_SRC (the build on the hive) and HAG_SHA (its sha256; empty: none built)
    HAG_SRC="$HAG_DIST/happy-agent-$(hag_target)"
    case "$(hag_target)" in darwin-arm64) HAG_SHA="${HIVE_AGENT_SHA_DARWIN_ARM64:-}" ;; linux-x64) HAG_SHA="${HIVE_AGENT_SHA_LINUX_X64:-}" ;; *) HAG_SHA="" ;; esac
}
hag_where() { # sets HAG_BIN (the installed path) and HAG_HOME (HAPPY_HOME_DIR); 1: not deployed here
    HAG_BIN=""; HAG_HOME=""
    if [ "$ROLE" = hive ]; then
        docker inspect happy-agent >/dev/null 2>&1 || return 1
        HAG_BIN="$(docker inspect -f '{{index .Config.Cmd 0}}' happy-agent)"
        HAG_HOME="$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' happy-agent | sed -n 's/^HAPPY_HOME_DIR=//p' | head -1)"
    elif [ "$OS" = Darwin ]; then
        [ -f "$HAG_PLIST" ] || return 1
        HAG_BIN="$(pl_raw "$HAG_PLIST" ProgramArguments.0)"
        HAG_HOME="$(pl_raw "$HAG_PLIST" EnvironmentVariables.HAPPY_HOME_DIR)"
    else
        systemctl --user cat happy-agent.service >/dev/null 2>&1 || return 1
        HAG_BIN="$(systemctl --user show -p ExecStart --value happy-agent | sed -n 's/.*argv\[\]=\([^ ;]*\).*/\1/p' | head -1)"
        HAG_HOME="$(systemctl --user show -p Environment --value happy-agent | tr ' ' '\n' | sed -n 's/^HAPPY_HOME_DIR=//p' | head -1)"
    fi
    [ -n "$HAG_HOME" ] || HAG_HOME="$HOME/.local/share/happy-agent/.happy"
    [ -n "$HAG_BIN" ]
}
hag_restart_how() {
    if [ "$ROLE" = hive ]; then echo "bash $SELFHOST/happy-agent/run-container.sh (a new container with --init and --pid host; the old one kept, renamed)"
    elif [ "$OS" = Darwin ]; then echo "launchctl kickstart -k gui/$(id -u)/$HAG_LABEL"
    else echo "systemctl --user restart happy-agent"; fi
}
# hag_run FILE ARGS...: a happy-agent binary against this host's daemon (on the hive, inside the
# container: the binary needs its glibc, and drain must signal from the daemon's side).
hag_run() {
    local f="$1"; shift
    if [ "$ROLE" = hive ]; then docker exec -u "$(id -u):$(id -g)" -e HAPPY_HOME_DIR="$HAG_HOME" happy-agent "$f" "$@" < /dev/null
    else HAPPY_HOME_DIR="$HAG_HOME" "$f" "$@" < /dev/null; fi
}
hag_pid() { local p; p="$(tr -cd 0-9 < "$HAG_HOME/agent/daemon.pid" 2>/dev/null || true)"; [ -n "$p" ] && ps -p "$p" >/dev/null 2>&1 && echo "$p"; }
hag_children() { # hag_children PID: one line per stdio child kind, sorted (no arguments beyond --url)
    local a rest k u
    [ -n "${1:-}" ] || return 0
    # Zombies (state Z, "[sh]": exited, not yet reaped) are no stdio server.
    { ps -axo ppid=,stat=,args= 2>/dev/null || true; } | awk -v p="$1" '$1 == p && $2 !~ /^Z/ { $1 = ""; $2 = ""; sub(/^ +/, ""); print }' | while read -r a rest; do
        case "$a" in
            node|*/node)
                k="${rest%% *}"
                case "$k" in */mcp.mjs) k="$(basename "$(dirname "$k")")/mcp.mjs" ;; *) k="$(basename "$k")" ;; esac
                u="$(printf '%s\n' "$rest" | sed -n 's/.*--url \([^ ]*\).*/\1/p')"
                echo "$k${u:+ $u}" ;;
            *) basename "$a" ;;
        esac
    done | LC_ALL=C sort
}
hag_ports() { # hag_ports PID: the TCP ports it listens on
    if [ "$OS" = Darwin ]; then lsof -nP -a -p "$1" -iTCP -sTCP:LISTEN 2>/dev/null | awk 'NR > 1 { sub(/.*:/, "", $9); print $9 }'
    else ss -ltnpH 2>/dev/null | awk -v p="pid=$1," 'index($0, p) { n = split($4, a, ":"); print a[n] }'; fi | LC_ALL=C sort -un
}
hag_ports_answer() { # hag_ports_answer PID: sets ports_out ("port:code ..."); 1 when one does not answer
    local p c bad=0
    ports_out=""
    for p in $(hag_ports "$1"); do
        c="$(curl -s -o /dev/null --max-time 3 -w '%{http_code}' "http://127.0.0.1:$p/" 2>/dev/null || true)"
        case "$c" in ''|000) bad=1; c=000 ;; esac
        ports_out="${ports_out:+$ports_out }$p:$c"
    done
    [ -n "$ports_out" ] || { ports_out="no listening port"; return 1; }
    return $bad
}
hag_status_ok() { # hag_status_ok PID: happy-agent status reports the daemon running as PID
    local s
    s="$(hag_run "$HAG_BIN" status 2>&1 || true)"
    case "$s" in *"Daemon is running"*) ;; *) return 1 ;; esac
    case "$s" in *"Daemon PID: $1"*) return 0 ;; esac
    return 1
}
hag_bin_ctime() { stat -c %Z "$1" 2>/dev/null || stat -f %c "$1"; }
# hag_runs_installed PID: it runs HAG_BIN as installed (Linux: its exe; a Mac: started after the install).
hag_runs_installed() {
    local e
    if [ -r "/proc/$1/exe" ] || [ -L "/proc/$1/exe" ]; then
        e="$(readlink "/proc/$1/exe" 2>/dev/null || true)"
        [ -z "$e" ] || { [ "$e" = "$HAG_BIN" ]; return; }
    fi
    [ "$(pid_epoch "$1" || echo 0)" -ge "$(hag_bin_ctime "$HAG_BIN")" ]
}
# hag_drain: a bounded `happy-agent drain`. Sets drain_out; 0 drained, 1 still busy at the
# deadline (the daemon stays draining), 2 the drain failed.
hag_drain() {
    local f="$WORK/agent-drain.out" dp i=0
    hag_run "$HAG_BIN" drain > "$f" 2>&1 &
    dp=$!
    while kill -0 "$dp" 2>/dev/null && [ "$i" -lt "$HAG_WAIT" ]; do sleep 1; i=$((i + 1)); done
    if kill -0 "$dp" 2>/dev/null; then
        kill "$dp" 2>/dev/null || true
        wait "$dp" 2>/dev/null || true
        drain_out="$(grep -v '^[[:space:]]*$' "$f" | tail -1 | cut -c1-200)"
        return 1
    fi
    if wait "$dp"; then drain_out="drained in ${i}s"; return 0; fi
    drain_out="$(grep -v '^[[:space:]]*$' "$f" | tail -1 | cut -c1-200)"
    return 2
}
hag_finisher_stop() { # an earlier run's finisher, if still waiting: this run takes over
    local p f="$REC_DIR/happy-agent-finisher.pid"
    p="$(tr -cd 0-9 < "$f" 2>/dev/null || true)"
    [ -n "$p" ] || return 0
    if ps -o args= -p "$p" 2>/dev/null | grep -q 'happy-agent-finisher'; then kill "$p" 2>/dev/null || true; say "    happy-agent: stopped the earlier finisher (pid $p); this run restarts it"; fi
}
hag_finisher() { # hag_finisher PID: restart the daemon once drained, detached
    local until=$(( $(date +%s) + HAG_FINISH )) launcher=""
    mkdir -p "$REC_DIR"
    command -v setsid >/dev/null 2>&1 && launcher=setsid
    if [ "$ROLE" = hive ]; then set -- "$1" "$until" bash "$SELFHOST/happy-agent/run-container.sh"
    elif [ "$OS" = Darwin ]; then set -- "$1" "$until" launchctl kickstart -k "gui/$(id -u)/$HAG_LABEL"
    else set -- "$1" "$until" systemctl --user restart happy-agent; fi
    # shellcheck disable=SC2016
    $launcher nohup bash -c '
        home=$1 pid=$2 until=$3; shift 3
        echo "$(date): waiting for the daemon (pid $pid) to drain, until $(date -r "$until" 2>/dev/null || date -d "@$until")"
        while [ "$(date +%s)" -lt "$until" ]; do
            cur="$(tr -cd 0-9 < "$home/agent/daemon.pid" 2>/dev/null || true)"
            [ "$cur" = "$pid" ] || { echo "$(date): the daemon is now pid ${cur:-none}: nothing to do"; exit 0; }
            if grep -q "\"phase\":\"drained\"" "$home/agent/drain.json" 2>/dev/null; then echo "$(date): drained: $*"; "$@"; exit $?; fi
            sleep 10
        done
        echo "$(date): not drained by the limit; left running, still draining"' happy-agent-finisher "$HAG_HOME" "$@" \
        >> "$REC_DIR/happy-agent-finisher.log" 2>&1 < /dev/null &
    echo $! > "$REC_DIR/happy-agent-finisher.pid"
}
hag_install() { # copy the build in (old binary to HAG_TRASH); dies when the copy is not the build
    local cur="" got old_v
    [ ! -f "$HAG_BIN" ] || cur="$(sha_file "$HAG_BIN")"
    if [ "$cur" = "$HAG_SHA" ]; then say "    happy-agent: $HAG_BIN is already the $(hag_target) build (${HAG_SHA:0:12})"; return 0; fi
    mkdir -p "$(dirname "$HAG_BIN")"
    if [ "$ROLE" = hive ]; then cp "$HAG_SRC" "$HAG_BIN.new"
    else scp -q -o BatchMode=yes -o ConnectTimeout=10 "$HAG_HIVE:$HAG_SRC" "$HAG_BIN.new" < /dev/null; fi
    chmod +x "$HAG_BIN.new"
    [ "$OS" != Darwin ] || xattr -d com.apple.quarantine "$HAG_BIN.new" 2>/dev/null || true
    [ "$(sha_file "$HAG_BIN.new")" = "$HAG_SHA" ] || die "happy-agent: the copy at $HAG_BIN.new is not the build (sha256 differs); $HAG_BIN untouched"
    got="$(hag_run "$HAG_BIN.new" -v 2>/dev/null | head -1 || true)"
    [ "$got" = "Happy Agent $HAG_VERSION" ] || die "happy-agent: $HAG_BIN.new says '$got', not 'Happy Agent $HAG_VERSION'; $HAG_BIN untouched"
    [ "$OS" != Darwin ] || codesign --verify --strict "$HAG_BIN.new" 2>/dev/null || die "happy-agent: $HAG_BIN.new's signature does not verify; $HAG_BIN untouched"
    if [ -e "$HAG_BIN" ]; then
        old_v="$(hag_run "$HAG_BIN" -v 2>/dev/null | head -1 || echo unknown)"
        mkdir -p "$HAG_TRASH"
        mv "$HAG_BIN" "$HAG_TRASH/$(basename "$HAG_BIN")"
        printf '%s: make hive-services (update-all) moved %s here (%s, sha256 %s) before installing the %s build %s (sha256 %s).\nRestore: stop the daemon, mv %s %s, start it.\n' \
            "$(date)" "$HAG_BIN" "$old_v" "${cur:-?}" "$(hag_target)" "$HAG_VERSION" "$HAG_SHA" "$HAG_TRASH/$(basename "$HAG_BIN")" "$HAG_BIN" >> "$HAG_TRASH/NOTE.txt"
    fi
    mv "$HAG_BIN.new" "$HAG_BIN"
    record happy-agent "$HAG_SHA"
    say "    happy-agent: installed the $(hag_target) build $HAG_VERSION (${HAG_SHA:0:12}) at $HAG_BIN${cur:+; the old one is in $HAG_TRASH}"
}
restart_agent() {
    local pid new="" kids want missing rc i ports_out drain_out how
    hag_where || { notready happy-agent "not deployed here (no container happy-agent, unit happy-agent.service or $HAG_PLIST)"; return 0; }
    hag_pick
    [ -n "$HAG_SHA" ] || { notready happy-agent "no $(hag_target) build on the hive ($HAG_SRC): make agent-build-all"; return 0; }
    pid="$(hag_pid || true)"
    how="$(hag_restart_how)"
    if [ "$CONFIRM" != 1 ]; then
        say "  happy-agent (pid ${pid:-none}, $HAG_BIN): would $([ "$FORCE" = 1 ] && echo 'skip the drain wait (FORCE=1)' || echo "drain it (at most ${HAG_WAIT}s; still busy: NOT READY, restarted by a finisher once drained)"),"
        say "    install the $(hag_target) build $HAG_VERSION (${HAG_SHA:0:12}) from $([ "$ROLE" = hive ] && echo "$HAG_SRC" || echo "$HAG_HIVE:$HAG_SRC") $([ "$(sha_file "$HAG_BIN" 2>/dev/null || true)" = "$HAG_SHA" ] && echo '(already installed)' || echo "(old one to $HAG_TRASH)"),"
        say "    restart it ($how), then check -v, status within 60 s, its ports and its stdio children ($(hag_children "$pid" | tr '\n' ',' | sed 's/,$//; s/,/, /g'))"
        HAG_RESTARTED=1; CHANGED=$((CHANGED + 1)); return 0
    fi
    hag_finisher_stop
    kids="$(hag_children "$pid")"
    if [ -n "$pid" ] && [ "$FORCE" != 1 ]; then
        say "  happy-agent (pid $pid): draining, at most ${HAG_WAIT}s"
        rc=0; hag_drain || rc=$?
        if [ "$rc" != 0 ]; then
            hag_install
            if [ "$rc" = 1 ]; then
                hag_finisher "$pid"
                notready happy-agent "still busy after ${HAG_WAIT}s of drain (${drain_out:-no progress line}); draining, it takes no new work: a finisher restarts it once drained ($REC_DIR/happy-agent-finisher.log)"
            else
                notready happy-agent "drain failed: ${drain_out:-no output}; left running on its old binary"
            fi
            return 0
        fi
        say "    $drain_out"
    elif [ "$FORCE" = 1 ]; then say "    FORCE=1: happy-agent restarts without waiting for its drain"; fi
    hag_install
    say "    happy-agent: $how"
    if [ "$ROLE" = hive ]; then bash "$SELFHOST/happy-agent/run-container.sh" < /dev/null 2>&1 | while IFS= read -r l; do say "      $l"; done
    elif [ "$OS" = Darwin ]; then launchctl kickstart -k "gui/$(id -u)/$HAG_LABEL"
    else systemctl --user restart happy-agent; fi
    for i in $(seq 1 60); do
        new="$(hag_pid || true)"
        [ -n "$new" ] && [ "$new" != "$pid" ] && hag_status_ok "$new" && break
        new=""; sleep 1
    done
    [ -n "$new" ] || die "happy-agent: status does not report a new daemon 60 s after the restart"
    hag_run "$HAG_BIN" -v 2>/dev/null | grep -qx "Happy Agent $HAG_VERSION" || die "happy-agent: -v is not 'Happy Agent $HAG_VERSION' after the install"
    hag_runs_installed "$new" || die "happy-agent: pid $new does not run $HAG_BIN as installed"
    if [ "$ROLE" = hive ]; then
        [ "$(docker inspect -f '{{.HostConfig.Init}}' happy-agent)" = true ] || die "happy-agent: the new container's HostConfig.Init is not true"
        [ "$(docker inspect -f '{{.HostConfig.PidMode}}' happy-agent)" = host ] || die "happy-agent: the new container's PidMode is not host"
    fi
    for i in $(seq 1 60); do
        missing="$(printf '%s\n' "$kids" | grep -v '^$' | LC_ALL=C comm -23 - <(hag_children "$new") | tr '\n' ',' | sed 's/,$//')"
        [ -z "$missing" ] && hag_ports_answer "$new" && break
        sleep 1
    done
    mkdir -p "$REC_DIR"; printf '%s\n' "$kids" | grep -v '^$' > "$REC_DIR/happy-agent.children" || true
    [ -z "$missing" ] || die "happy-agent: its stdio children did not come back within 60 s: $missing"
    hag_ports_answer "$new" || die "happy-agent: a port does not answer HTTP: $ports_out"
    HAG_RESTARTED=1; CHANGED=$((CHANGED + 1))
    say "    happy-agent: restarted (pid $new, $HAG_VERSION ${HAG_SHA:0:12}), status running, ports $ports_out, children back: $(printf '%s\n' "$kids" | grep -c . || true)"
}
check_agent() {
    local pid started v sha probs="" ports_out h kids missing="" want="$REC_DIR/happy-agent.children"
    hag_where || { ready "$1" - - "not deployed" "NOT READY" "no container happy-agent, unit happy-agent.service or $HAG_PLIST here"; return; }
    hag_pick
    pid="$(hag_pid || true)"
    [ -n "$pid" ] || { ready "$1" - - "not running" "NOT READY" "no live pid in $HAG_HOME/agent/daemon.pid"; return; }
    started="$(pid_epoch "$pid" || true)"
    v="$(hag_run "$HAG_BIN" -v 2>/dev/null | head -1 || true)"
    sha="$(sha_file "$HAG_BIN" 2>/dev/null || true)"
    [ "$v" = "Happy Agent $HAG_VERSION" ] || probs="$probs; -v says '${v:-nothing}', not $HAG_VERSION"
    if [ -z "$HAG_SHA" ]; then probs="$probs; no $(hag_target) build on the hive to compare with"
    elif [ "$sha" != "$HAG_SHA" ]; then probs="$probs; the installed binary is not the current build"; fi
    hag_status_ok "$pid" || probs="$probs; status does not report pid $pid running"
    hag_runs_installed "$pid" || probs="$probs; it runs a binary replaced since it started"
    fresh "$started" || probs="$probs; $STALE"
    if [ "$ROLE" = hive ]; then
        [ "$(docker inspect -f '{{.HostConfig.Init}}' happy-agent)" = true ] || probs="$probs; HostConfig.Init is not true"
        [ "$(docker inspect -f '{{.HostConfig.PidMode}}' happy-agent)" = host ] || probs="$probs; PidMode is not host"
    fi
    hag_ports_answer "$pid" || probs="$probs; a port does not answer"
    kids="$(hag_children "$pid")"
    [ ! -s "$want" ] || missing="$(LC_ALL=C comm -23 "$want" <(printf '%s\n' "$kids" | grep -v '^$') | tr '\n' ',' | sed 's/,$//')"
    [ -z "$missing" ] || probs="$probs; stdio children missing: $missing"
    h="status ok pid $pid; ports $ports_out"
    if [ -n "$probs" ]; then ready "$1" "$HAG_VERSION ${sha:0:8}" "$(iso "$started")" "$h" "NOT READY" "${probs#; }"
    else ready "$1" "$HAG_VERSION ${sha:0:8}" "$(iso "$started")" "$h" OK "children: $(printf '%s\n' "$kids" | grep -v '^$' | tr '\n' ',' | sed 's/,$//; s/,/, /g')"; fi
}

# ============================================================================================
# A node: browser access, what the phone needs to show this node's chats' live browser. The phone
# reaches the hive's bridge (its LAN listener, :6090) through a host workspace on this node's
# Happy Agent; this node's chats reach the stack through the hive's LAN gateway (:8904).
# Restart: when the agent has no active host workspace, ~/happy is registered as a host project
# (POST /v0/projects on its server.sock), which gives it one; otherwise nothing changes.
# Check: that workspace, then the reach from here: the bridge answers 404 for an unknown chat,
# the gateway answers HTTP. A timeout is a firewall on the hive (one LAN-wide rule, run once by
# hand: browser-stack/browser/README.md, "Firewall"); a dropped connection is an allowlist.
# ============================================================================================
BA_BRIDGE="${HIVE_BRIDGE_URL:-http://192.168.2.72:6090}"
BA_DOC="browser-stack/browser/README.md, section Firewall"
ba_api() { # ba_api PATH [curl options]: the local Happy Agent's REST API (the token from a 600 file, not argv)
    [ -f "$WORK/ba.auth" ] || { (umask 077; printf 'Authorization: Bearer %s\n' "$(cat "$HAG_HOME/agent/token")" > "$WORK/ba.auth"); }
    curl -sS --max-time 10 --unix-socket "$HAG_HOME/agent/server.sock" -H @"$WORK/ba.auth" "http://localhost$@"
}
ba_host_ws() { # the path of the agent's first active host workspace (empty: none); 1: the API did not answer
    local out
    out="$(ba_api /v0/workspaces)" || return 1
    printf '%s' "$out" | jq -er '.workspaces' >/dev/null 2>&1 || return 1
    printf '%s' "$out" | jq -r '[.workspaces[] | select(.status == "active" and .compute.type == "host")][0].compute.path // empty'
}
ba_prereq() { # ba_prereq: 0 when the agent's API can be asked here; else sets ba_why
    ba_why=""
    command -v jq >/dev/null 2>&1 || { ba_why="no jq here"; return 1; }
    hag_where || { ba_why="no Happy Agent here (the happy-agent row)"; return 1; }
    [ -S "$HAG_HOME/agent/server.sock" ] && [ -f "$HAG_HOME/agent/token" ] || { ba_why="no $HAG_HOME/agent/server.sock or token"; return 1; }
}
restart_browser_access() {
    local ws out
    ba_prereq || { notready browser-access "$ba_why"; return; }
    ws="$(ba_host_ws)" || { notready browser-access "the Happy Agent API on $HAG_HOME/agent/server.sock did not answer"; return; }
    if [ -n "$ws" ]; then say "    browser-access: the Happy Agent has a host workspace ($ws)"; return; fi
    [ -d "$HOME/happy" ] || { notready browser-access "no host workspace on the Happy Agent, and no $HOME/happy to register as one"; return; }
    if [ "$CONFIRM" != 1 ]; then
        say "  would register $HOME/happy as a host project on the Happy Agent (it has no host workspace, so the phone has no way to this node's live browser)"
        CHANGED=$((CHANGED + 1)); return
    fi
    out="$(ba_api /v0/projects -X POST -H 'Content-Type: application/json' -d "$(jq -cn --arg p "$HOME/happy" '{path: $p}')" 2>&1 || true)"
    ws="$(ba_host_ws || true)"
    [ -n "$ws" ] || { notready browser-access "registered $HOME/happy, but the Happy Agent still has no active host workspace: $(printf '%s' "$out" | head -c 200)"; return; }
    CHANGED=$((CHANGED + 1))
    say "    browser-access: registered $HOME/happy as a host project; host workspace $ws"
}
# ba_reach NAME URL WANT ALLOW: one probe from here; appends to ba_h and (on a problem) ba_probs.
# WANT: the HTTP code (any: any answer). ALLOW: what to fix when the far end drops this node.
ba_reach() {
    local c rc=0 hp="${2#http://}"; hp="${hp%%/*}"
    c="$(curl -s -o /dev/null -w '%{http_code}' --connect-timeout 5 --max-time 10 "$2" < /dev/null)" || rc=$?
    ba_h="$ba_h; $1 $hp $([ "$rc" = 0 ] && echo "$c" || echo "curl $rc")"
    case "$rc" in
        0)  if [ "$c" = 403 ] && [ "$3" != 403 ]; then ba_probs="$ba_probs; $1 $hp refuses this node (403): $4"
            elif [ "$3" != any ] && [ "$c" != "$3" ]; then ba_probs="$ba_probs; $1 $hp answered $c, not $3"; fi ;;
        28) ba_probs="$ba_probs; $1 $hp timed out: a firewall on the hive drops this node; open it once for the LAN, see $BA_DOC" ;;
        52|56) ba_probs="$ba_probs; $1 $hp dropped the connection: $4" ;;
        7)  ba_probs="$ba_probs; $1 $hp refused the connection: its listener is down on the hive, or a firewall rejects (see $BA_DOC)" ;;
        *)  ba_probs="$ba_probs; $1 $hp: curl exit $rc" ;;
    esac
}
check_browser_access() {
    local ws="" ba_h="" ba_probs="" fix="this node is in NODES (selfhost/nodes.mk) and its ssh alias resolves to its LAN address (ssh -G); update-all on the hive then"
    if ! ba_prereq; then ready "$1" - - "$ba_why" "NOT READY" "$ba_why"; return; fi
    if ws="$(ba_host_ws)"; then
        [ -n "$ws" ] || ba_probs="$ba_probs; the Happy Agent has no active host workspace, so the phone has no way in (update-all registers $HOME/happy)"
    else ba_probs="$ba_probs; the Happy Agent API on $HAG_HOME/agent/server.sock did not answer"; fi
    ba_reach bridge "$BA_BRIDGE/live/chat/0" 404 "not in the bridge's BRIDGE_LAN_ALLOW: check $fix restarts the bridge with it"
    ba_reach gateway "$GW_URL/" any "not in the gateway's clients (BROWSER_STACK_MACS): check $fix writes the gateway config"
    if [ -n "$ba_probs" ]; then ready "$1" - - "workspace ${ws:-none}$ba_h" "NOT READY" "${ba_probs#; }"
    else ready "$1" - - "workspace $ws$ba_h" OK "the phone reaches this node's live browser through its host workspace"; fi
}

# ============================================================================================
# The hive: the LAN gateway's clients, one per node (NODES, selfhost/nodes.mk). Restart: a key
# for any node without one (make gateway-keys; existing keys are kept), the gateway config
# written when it lacks one (make gateway-config WRITE=1: backed up first; agentgateway reloads
# it itself), then each node's key copied onto it when the node's copy differs (make
# gateway-node-keys). Never sudo. Check: every node has a key and the config needs no change.
# ============================================================================================
gwl_make() { mk "$@" 2>&1; }
restart_gateway_lan() {
    local out
    if [ "$CONFIRM" != 1 ]; then
        say "  would make a gateway key for any node without one, write the gateway config when it lacks a node, and copy each node's key to it when it differs"
        return
    fi
    out="$(gwl_make gateway-keys)" || { notready gateway-lan "make gateway-keys failed: $(printf '%s\n' "$out" | tail -1)"; return; }
    printf '%s\n' "$out" | grep 'key made' | sed 's/^/    gateway-lan: /' || true
    out="$(gwl_make gateway-config WRITE=1)" || { notready gateway-lan "make gateway-config WRITE=1 failed: $(printf '%s\n' "$out" | tail -1)"; return; }
    if printf '%s\n' "$out" | grep -q '^written'; then
        CHANGED=$((CHANGED + 1)); say "    gateway-lan: config written ($(printf '%s\n' "$out" | grep '^backed up' || true))"
    fi
    out="$(gwl_make gateway-node-keys)" || { notready gateway-lan "make gateway-node-keys failed: $(printf '%s\n' "$out" | grep -v 'key unchanged' | tail -2 | tr '\n' ' ')"; return; }
    printf '%s\n' "$out" | grep -v 'key unchanged' | sed 's/^/    gateway-lan: /' || true
    say "    gateway-lan: every node has its key and is in the gateway config"
}
check_gateway_lan() {
    local out
    out="$(gwl_make gateway-config)" || { ready "$1" - - "make gateway-config failed" "NOT READY" "$(printf '%s\n' "$out" | tail -1)"; return; }
    if [ "$(printf '%s\n' "$out" | head -1)" = "no change" ]; then
        ready "$1" - - "$(printf '%s\n' "$out" | grep '^validate' || true)" OK "every node in NODES has a key and is in the gateway config"
    else ready "$1" - - "the config differs from what NODES gives" "NOT READY" "update-all writes it (make gateway-config WRITE=1)"; fi
}

# ============================================================================================
# Not built from this repo: reported only (status "external"), never restarted.
# ============================================================================================
check_external() {
    local h
    if [ "$ROLE" = hive ]; then
        h="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' happy-selfhost-postgres-1 2>/dev/null || echo 'no container')"
        ready postgres "$(docker inspect -f '{{.Config.Image}}' happy-selfhost-postgres-1 2>/dev/null || echo -)" \
            "$(iso "$(docker_epoch happy-selfhost-postgres-1 2>/dev/null || true)")" "$h" external "compose happy-selfhost; restarted only by make server-rs when its config changes"
        h="$(systemctl is-active vllm-sr-router.service 2>/dev/null || true)"
        ready vllm-sr-router - - "${h:-unknown}" external "removed from the gateway path 2026-11-07 (agentgateway config); not ours"
        local agpid agmiss
        agpid="$(systemctl show -p MainPID --value agentgateway.service 2>/dev/null || echo 0)"
        if [ "${agpid:-0}" = 0 ]; then h="not running"
        else agmiss="$(ag_ports)"; if [ -n "$agmiss" ]; then h="pid $agpid, not listening on $agmiss"; else h="pid $agpid, :8903 :8904 listening"; fi; fi
        ready agentgateway "$(/usr/local/bin/agentgateway --version 2>/dev/null | sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' | head -1)" \
            "$( [ "${agpid:-0}" != 0 ] && iso "$(pid_epoch "$agpid")" || echo -)" "$h" external "system unit; not restarted by update-all (its stdio children are gateway-*-mcp)"
    elif [ "$OS" = Darwin ]; then
        h="$(/opt/homebrew/bin/livekit-server --version 2>/dev/null | head -1 || true)"
        ready livekit-server "${h:-missing}" - "$([ -x /opt/homebrew/bin/livekit-server ] && echo installed || echo missing)" external "the Homebrew binary com.happy.livekit runs; its config is voice-livekit"
    else
        local port pid
        for port in 8081 8082; do
            pid="$(ss -ltnpH "( sport = :$port )" 2>/dev/null | sed -n 's/.*pid=\([0-9]*\).*/\1/p' | head -1)"
            ready "llm-:$port" "$( [ -n "$pid" ] && ps -o comm= -p "$pid" || echo -)" "$( [ -n "$pid" ] && iso "$(pid_epoch "$pid")" || echo -)" \
                "$(http_ok "http://127.0.0.1:$port/v1/models" 3 && echo '/v1/models ok' || echo 'not answering')" external "llama-server / vLLM from ~/gpu-setup; not ours"
        done
        pid="$(pgrep -f 'vllm serve' 2>/dev/null | head -1 || true)"
        [ -z "$pid" ] || ready vllm "$(ps -o args= -p "$pid" | tr ' ' '\n' | grep -m1 '/models/' | xargs basename 2>/dev/null || echo vllm)" "$(iso "$(pid_epoch "$pid")")" "pid $pid" external "~/gpu-setup; not ours"
    fi
}

# ============================================================================================
# The run: this host's registry rows, restarted (once per restart fn, in order) or checked.
# ============================================================================================
case "$OS" in Linux|Darwin) ;; *) die "unsupported OS $OS" ;; esac
BRIDGE_DEFERRED=0
if [ "$MODE" = list ]; then
    # The up-front list (update-all): "@@hive-list host service build restart note" per row here.
    printf '%s\n' "$REGISTRY" | sed 's/#.*//' | while read -r h s b r c note; do
        if [ -n "$c" ] && host_matches "$h"; then printf '@@hive-list\t%s\t%s\t%s\t%s\t%s\n' "$NODE_NAME" "$s" "$b" "$r" "$note"; fi
    done
    exit 0
fi
reg_rows > "$WORK/rows"
if [ "$MODE" = check ]; then
    while read -r s b r c; do
        type "check_$c" >/dev/null 2>&1 || die "the registry names check '$c' for $s, but node-services.sh has no check_$c"
        "check_$c" "$s" < /dev/null
    done < "$WORK/rows"
    exit 0
fi
[ -z "$ONLY" ] || say "  only: $ONLY"
fn_wanted() { local s b r c; while read -r s b r c; do [ "$r" = "$1" ] && wanted "$s" && return 0; done < "$WORK/rows"; return 1; }
for fn in $(awk '$3 !~ /^step:/ && $3 != "report" && $3 != "-" && !seen[$3]++ {print $3}' "$WORK/rows"); do
    fn_wanted "$fn" || continue
    type "restart_$fn" >/dev/null 2>&1 || die "the registry names restart '$fn', but node-services.sh has no restart_$fn"
    "restart_$fn" < /dev/null
done
if [ "$CONFIRM" = 1 ]; then say "  services: $CHANGED restarted, all healthy$([ "$DEFERRED" = 0 ] || echo "; $DEFERRED NOT READY (left running)")"; else say "  services: $CHANGED would restart$([ "$DEFERRED" = 0 ] || echo "; $DEFERRED NOT READY")"; fi
