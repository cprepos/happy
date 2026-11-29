# node-services.sh: rebuild and restart the long-running services a host runs from this repo,
# from the hive snapshot, then check each is healthy and on the new code (addons).
#
# Piped to each host by `make hive-services` / update-all as `/bin/bash -s` (over ssh for a
# node, locally on the hive). bash 3.2 safe. Without HIVE_CONFIRM=1 it only prints the plan.
# Stops at the first failure. Never signals a chat or the CLI daemon (the repoint step owns it).
#
# A service restarts only when the code it runs differs from the snapshot's (a sha256 over its
# source files; the per-file list says which), so a run with nothing changed restarts nothing.
# The hive's browser stack is the exception: with BROWSER_RESTART=always (the default) every
# piece of it restarts, each once it is idle (below); BROWSER_RESTART=changed restarts only what
# changed, as above, and leaves the per-chat pods alone.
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
# only once it is idle, waiting at most HIVE_BROWSER_WAIT s (120); still busy then, it is left
# running and reported "deferred: busy (why)", never forced. Idle means: docker-proxy and
# launcher, no pod starting, stopping or restarting; controller and browser-node (the shared
# browser), no live session in it; the bridge, also no request in flight, no held link (a human
# takeover or a pending approval) and no live view open. After the bridge: healthy, the same
# pods with the same chats and session ids as before, the running stdio MCP servers still up,
# and a new one lists the browser's tools through it. A pod (POST /api/pod/restart on the
# bridge): once no browser call, approval or takeover is pending and no live view is open, its
# login is saved and it is recreated under the same name, slot, chat and agent instance id on
# the same profile dir; its session comes back under the same id with the same tabs and the
# same tab in front. A spare pod is just replaced. Last, the upstream Happy Agent's own stdio
# MCP server for the browser (this repo's mcp.mjs, which the agent keeps running for weeks and
# nothing else restarts): once the agent has no run under way, it is stopped with SIGTERM and
# the agent starts it again on the current code (BROWSER_ONLY piece: agent-mcp). Stops at the
# first failure.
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
# HIVE_BROWSER_RESTART (always|changed), HIVE_BROWSER_WAIT (s), HIVE_BROWSER_ONLY (make
# hive-browser-restart: the pieces to restart, e.g. "launcher bridge pod-3"; empty: all).

set -euo pipefail
CONFIRM="${HIVE_CONFIRM:-0}"
NODE_NAME="${HIVE_NODE_NAME:-$(hostname -s 2>/dev/null || hostname)}"
EXPECT="${HIVE_EXPECT_ID:-}"
ROLE="${HIVE_ROLE:-node}"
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
BROWSER_ONLY="${HIVE_BROWSER_ONLY:-}"   # make hive-browser-restart: only these pieces (svc names, pod-<slot>)
case "$BROWSER_RESTART" in always|changed) ;; *) die "BROWSER_RESTART must be always or changed, not $BROWSER_RESTART" ;; esac
case "$BROWSER_WAIT" in ''|*[!0-9]*) die "HIVE_BROWSER_WAIT must be a number of seconds" ;; esac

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

# ============================================================================================
# The hive: the browser stack's containers.
# ============================================================================================
hive_services() {
    SRC="${HIVE_SERVICES_SRC:?}"
    local SELFHOST="${HIVE_SELFHOST_DIR:?}" BDIR wd hashes svc c srcs files h rec started newest changed why drift want have before after i health
    local launcher_ok=1 bridge_ok=1 out rc mcp_before mcp_left slot pstate pchat label npods
    BDIR="$(cd "$SRC/browser-stack/browser" && pwd -P)"
    # The graceful checks and the pod restarts (stdin closed: this script itself is on stdin).
    sr() { node "$BDIR/scripts/stack-restart.mjs" "$@" < /dev/null; }
    # gate SVC: wait (bounded) until SVC may restart. 0: go; 1: still busy, reported, left running.
    gate() {
        local o r=0
        case "$1" in
            docker-proxy|launcher) o="$(sr drain launcher "$BROWSER_WAIT" 2>&1)" || r=$? ;;
            controller|browser-node) o="$(sr controller-idle "$BROWSER_WAIT" 2>&1)" || r=$? ;;
            bridge) o="$(sr drain bridge "$BROWSER_WAIT" 2>&1)" || r=$? ;;
        esac
        if [ "$r" = 0 ]; then say "    $o"; return 0; fi
        if [ "$r" = 3 ]; then say "    $1: $o; left running"; DEFERRED=$((DEFERRED + 1)); return 1; fi
        say "    $o"; die "the idle check for $1 failed"
    }
    only() { [ -z "$BROWSER_ONLY" ] || case " $BROWSER_ONLY " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }
    idle_means() {
        case "$1" in
            docker-proxy|launcher) echo "no pod starting, stopping or restarting" ;;
            controller|browser-node) echo "no live session in the shared browser" ;;
            bridge) echo "no request in flight, no held link (takeover or approval), no live view open, no pod moving" ;;
        esac
    }
    c="$(docker ps -q --filter label=com.docker.compose.project=happy-browser --filter label=com.docker.compose.service=bridge | head -1)"
    if [ -z "$c" ]; then
        say "  browser stack (compose project happy-browser): not running; nothing to restart (make browser-up starts it)"
        return 0
    fi
    wd="$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project.working_dir"}}' "$c")"
    [ "$(cd "$wd" 2>/dev/null && pwd -P)" = "$BDIR" ] || die "the browser stack runs from $wd, not this checkout's $BDIR; refusing"
    # The compose config each service would get now; a container on another config is recreated.
    hashes="$WORK/config-hashes"
    env -u DRY_RUN -u CONFIRM make -s -C "$SELFHOST" --no-print-directory browser-config-hash > "$hashes" 2>"$WORK/config-hash.err" \
        || { sed 's/^/    /' "$WORK/config-hash.err"; die "make browser-config-hash failed"; }
    say "  browser stack: compose project happy-browser from $BDIR (the hive's checkout)"
    for svc in docker-proxy launcher controller browser-node bridge; do
        case "$svc" in
            docker-proxy) srcs="docker-proxy" ;;
            # What the launcher reads at start; a pod's own mounts are read when the pod starts.
            launcher)     srcs="launcher compose.browser.yml seccomp scripts/screen-capture.py" ;;
            controller)   srcs="controller-patch/happy_live_frames.py" ;;
            browser-node) srcs="kiosk/policy.json kiosk/fluxbox kiosk/happy-kiosk.mjs scripts/browser-node-entrypoint.sh" ;;
            bridge)       srcs="bridge" ;;
        esac
        c="happy-browser-$svc-1"
        if ! docker inspect "$c" >/dev/null 2>&1; then say "  $svc: no container $c; skipped"; continue; fi
        if ! only "$svc"; then say "  $svc: not in BROWSER_ONLY ($BROWSER_ONLY); skipped"; continue; fi
        # shellcheck disable=SC2086
        list_files "$BDIR" $srcs > "$WORK/$svc.files"
        file_sums "$BDIR" < "$WORK/$svc.files" > "$WORK/$svc.sums"
        h="$(sha_stdin < "$WORK/$svc.sums")"
        rec="$(recorded_hash "browser-$svc")"
        changed=0; why=""
        if [ -n "$rec" ]; then
            [ "$rec" = "$h" ] || { changed=1; why="its sources changed since its last restart by the hive (sha ${rec:0:12} -> ${h:0:12})"; }
        else
            started="$(date -d "$(docker inspect -f '{{.State.StartedAt}}' "$c")" +%s)"
            newest=0
            while IFS= read -r f; do
                [ -f "$BDIR/$f" ] || continue
                i="$(stat -c %Y "$BDIR/$f")"; [ "$i" -gt "$newest" ] && newest="$i" && files="$f"
            done < "$WORK/$svc.files"
            [ "$newest" -le "$started" ] || { changed=1; why="no record; $files (and maybe more) is newer than the container's start"; }
        fi
        want="$(awk -v s="$svc" '$1 == s {print $2}' "$hashes")"
        have="$(docker inspect -f '{{index .Config.Labels "com.docker.compose.config-hash"}}' "$c")"
        drift=0
        [ -n "$want" ] && [ "$want" != "$have" ] && drift=1
        if [ "$changed" = 0 ] && [ "$drift" = 0 ]; then
            if [ "$BROWSER_RESTART" = changed ]; then
                say "  $svc: up to date (sources sha ${h:0:12}, compose config unchanged)"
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
            say "    once idle ($(idle_means "$svc"); waits up to ${BROWSER_WAIT} s, else deferred: busy)$([ "$svc" = bridge ] && echo '; then checks: healthy, the same pods, chats and session ids, the stdio MCP servers still up and a new one listing the tools')"
            CHANGED=$((CHANGED + 1)); continue
        fi
        if ! gate "$svc"; then
            [ "$svc" = launcher ] && launcher_ok=0
            [ "$svc" = bridge ] && bridge_ok=0
            continue
        fi
        if [ "$svc" = bridge ]; then
            sr snapshot "$WORK/sessions.json" | sed 's/^/      before: /' || die "reading the bridge's sessions failed"
            mcp_before="$(pgrep -f 'bridge/mcp\.mjs' | LC_ALL=C sort || true)"
        fi
        before="$(docker inspect -f '{{.Id}} {{.State.StartedAt}}' "$c")"
        if [ "$svc" = bridge ]; then
            env -u DRY_RUN -u CONFIRM make -s -C "$SELFHOST" --no-print-directory browser-bridge-restart $([ "$drift" = 1 ] && echo BRIDGE_ENV=1) 2>&1 \
                | sed 's/^/      /' || die "make browser-bridge-restart failed"
        elif [ "$drift" = 1 ]; then
            env -u DRY_RUN -u CONFIRM make -s -C "$SELFHOST" --no-print-directory browser-svc-recreate BROWSER_SVC="$svc" 2>&1 \
                | sed 's/^/      /' || die "make browser-svc-recreate BROWSER_SVC=$svc failed"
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
    npods="$(docker ps -q --filter label=happy-browser.pod=1 --filter label=happy-browser.project=happy-browser --filter label=happy-browser.role=controller | wc -l | tr -d ' ')"
    [ "$npods" != 0 ] || npods="$(docker ps -q --filter label=happy-browser.pod=1 --filter label=happy-browser.project=happy-browser | wc -l | tr -d ' ')"
    if [ "$BROWSER_RESTART" = changed ]; then
        [ "$npods" = 0 ] || say "  skipped: the per-chat browser pods (BROWSER_RESTART=changed); each new pod starts on the checkout's files"
    elif [ "$npods" = 0 ]; then
        say "  per-chat pods: none running"
    elif [ "$launcher_ok" = 0 ]; then
        say "  per-chat pods: skipped: the launcher was not restarted onto this code (deferred), so it cannot restart a pod in place"
    else
        sr pods > "$WORK/pods" 2>&1 || { sed 's/^/    /' "$WORK/pods"; die "listing the pods failed"; }
        while read -r slot pstate pchat; do
            if ! only "pod-$slot"; then say "  pod slot $slot: not in BROWSER_ONLY; skipped"; continue; fi
            case "$pstate" in
                assigned) label="slot $slot (chat $pchat…)" ;;
                ready) label="slot $slot (a spare)" ;;
                *) say "  pod slot $slot: $pstate; skipped (neither in use nor a ready spare)"; continue ;;
            esac
            if [ "$CONFIRM" != 1 ]; then
                if [ "$pstate" = ready ]; then say "  pod $label: would replace it with a new spare on this code"
                else say "  pod $label: would restart it once idle (no browser call, approval or takeover pending, no live view open; waits up to ${BROWSER_WAIT} s, else deferred: busy), keeping its name, chat, agent instance id, profile and login, its session id and its tabs; then checks the same session and tabs"; fi
                CHANGED=$((CHANGED + 1)); continue
            fi
            rc=0; out="$(sr pod-restart "$slot" "$BROWSER_WAIT" 2>&1)" || rc=$?
            case "$rc" in
                0) say "  pod $out"; CHANGED=$((CHANGED + 1)) ;;
                3) say "  pod $out; left running"; DEFERRED=$((DEFERRED + 1)) ;;
                4) say "  per-chat pods: $out; skipped (the bridge was not restarted onto this code)"; break ;;
                *) say "  pod $out"; die "restarting the pod in slot $slot failed" ;;
            esac
        done < "$WORK/pods"
    fi
    # The upstream Happy Agent's long-lived browser MCP server (its chats' bridge client).
    if ! only agent-mcp; then
        :
    elif [ "$bridge_ok" = 0 ]; then
        say "  Happy Agent browser MCP server: skipped: the bridge was deferred, so it stays on the code that matches it"
    elif [ "$CONFIRM" != 1 ]; then
        out="$(sr agent-mcp "$BROWSER_RESTART" "$BDIR/bridge/mcp.mjs" plan 2>&1)" || die "$out"
        while IFS= read -r line; do say "  $line"; done <<< "$out"
        case "$out" in *"would stop"*) CHANGED=$((CHANGED + 1)) ;; esac
    else
        rc=0; out="$(sr agent-mcp "$BROWSER_RESTART" "$BDIR/bridge/mcp.mjs" "$BROWSER_WAIT" 2>&1)" || rc=$?
        say "  $(printf '%s' "$out" | paste -sd ';' - | sed 's/;/; /g')"
        case "$rc" in
            0) case "$out" in *stopped*) CHANGED=$((CHANGED + 1)) ;; esac ;;
            3) DEFERRED=$((DEFERRED + 1)) ;;
            *) die "refreshing the Happy Agent browser MCP server failed" ;;
        esac
    fi
    # The secret filler runs a reviewed release as its own account; only reported here.
    local rel
    rel="$({ readlink /srv/happy-filler/current 2>/dev/null || true; } | sed -n 's#.*releases/\([0-9a-f]\{40\}\)$#\1#p')"
    if [ -n "$rel" ]; then
        if git -C "$SRC" cat-file -e "$rel^{commit}" 2>/dev/null && git -C "$SRC" diff --quiet "$rel" -- browser-stack/browser/filler 2>/dev/null; then
            say "  skipped: happy-filler (release ${rel:0:12}): its code is unchanged in this checkout"
        else
            say "  skipped: happy-filler (release ${rel:0:12}): its code differs from this checkout; it installs only a reviewed commit, as its own account: make filler-install COMMIT=<sha>"
        fi
    fi
}

# ============================================================================================
# A Mac node: the voice jobs.
# ============================================================================================
mac_services() {
    local DOMAIN cur uv done_venvs="" label plist suffix arg0 arg1 n run_root want_args wd env_repo env_venv py req_old req_new \
          h_old h_new diffs old_pid pid ok i health port url
    DOMAIN="gui/$(id -u)"
    cur="$HOME/happy-hive/current"
    [ -d "$cur" ] || die "$cur missing: run make hive-rollout first"
    SNAP="$(cd "$cur" && pwd -P)"
    local stamp
    stamp="$({ sed -n 's/^ *"id": *"\([^"]*\)".*/\1/p' "$SNAP/packages/happy-cli/dist/hive-stamp.json" 2>/dev/null || true; } | head -1)"
    if [ -n "$EXPECT" ] && [ "$stamp" != "$EXPECT" ]; then
        [ "$CONFIRM" = 1 ] && die "~/happy-hive/current is ${stamp:-unstamped}, not $EXPECT: run the rollout first"
        say "  dry run ahead of the rollout: current is ${stamp:-unstamped}; the jobs are compared with that until $EXPECT is installed"
    fi
    [ -f "$SNAP/.hive/done" ] || die "$SNAP is not a finished hive build"
    say "  voice jobs: compared with the snapshot $SNAP"
    pl_json() { plutil -extract "$2" json -o - "$1" 2>/dev/null | sed 's#\\/#/#g'; }
    pl_raw() { plutil -extract "$2" raw -o - "$1" 2>/dev/null || true; }
    job_pid() { { launchctl print "$DOMAIN/$1" 2>/dev/null || true; } | sed -n 's/^[[:space:]]*pid = \([0-9][0-9]*\)$/\1/p' | head -1; }
    for label in com.happy.livekit com.happy.voice-stt com.happy.voice-tts com.happy.voice-agent; do
        plist="$HOME/Library/LaunchAgents/$label.plist"
        [ -f "$plist" ] || { say "  $label: not installed; skipped"; continue; }
        n=0; while plutil -extract "ProgramArguments.$n" raw -o - "$plist" >/dev/null 2>&1; do n=$((n + 1)); done
        arg0="$(pl_raw "$plist" ProgramArguments.0)"
        arg1="$(pl_raw "$plist" ProgramArguments.1)"
        env_repo=""; env_venv=""; py=""; req_old=""
        # Each job's code dir (run_root) from its own plist, and the shape it must have.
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
        # The snapshot's file list, summed in both dirs: a file only the running dir has (an
        # untracked experiment) does not count.
        # shellcheck disable=SC2086
        list_files "$SNAP" $srcs > "$WORK/$label.files"
        file_sums "$run_root" < "$WORK/$label.files" > "$WORK/$label.old"
        file_sums "$SNAP" < "$WORK/$label.files" > "$WORK/$label.new"
        h_old="$(sha_stdin < "$WORK/$label.old")"; h_new="$(sha_stdin < "$WORK/$label.new")"
        old_pid="$(job_pid "$label")"
        if [ "$h_old" = "$h_new" ]; then
            if [ "$run_root" = "$SNAP" ]; then say "  $label: up to date (runs the snapshot, pid ${old_pid:-none})"
            else say "  $label: up to date (runs $run_root, the same code as the snapshot; left there, no restart; pid ${old_pid:-none})"; fi
            continue
        fi
        diffs="$(differing "$WORK/$label.old" "$WORK/$label.new")"
        say "  $label: runs $run_root (pid ${old_pid:-none}); changed in the snapshot: $diffs"
        [ -x "$py" ] || die "$label: its python $py is missing"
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
        local need_req=0
        if [ -n "$req_new" ] && ! cmp -s "$req_old" "$req_new"; then
            in_venvs() { case " $done_venvs " in *" $1 "*) return 0 ;; esac; return 1; }
            in_venvs "$py" || need_req=1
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
            [ -x "$uv" ] || die "$label: requirements.txt changed and uv is not installed (it installs into the venv, which has no pip)"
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
        url=""
        case "$label" in
            com.happy.livekit) url="http://127.0.0.1:$(sed -n 's/^port: *\([0-9]*\).*/\1/p' "$SNAP/$suffix" | head -1)/" ;;
            com.happy.voice-stt) port="$(pl_raw "$plist" EnvironmentVariables.STT_PORT)"; url="http://127.0.0.1:${port:-8090}/health" ;;
            com.happy.voice-tts) port="$(pl_raw "$plist" EnvironmentVariables.TTS_PORT)"; url="http://127.0.0.1:${port:-8880}/health" ;;
        esac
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
    # Reported only: not built from this repo, or owned by another step.
    if [ -f "$HOME/.local/share/browser-stack/client/mcp-gateway-client.mjs" ]; then
        if cmp -s "$HOME/.local/share/browser-stack/client/mcp-gateway-client.mjs" "$SNAP/browser-stack/client/mcp-gateway-client.mjs"; then
            say "  skipped: the MCP gateway client (~/.local/share/browser-stack/client): same as the snapshot's; the upstream happy-agent spawns it per session"
        else
            say "  skipped: the MCP gateway client (~/.local/share/browser-stack/client) DIFFERS from the snapshot's browser-stack/client; not updated here (the upstream happy-agent spawns it per session)"
        fi
    fi
}

case "$(uname -s)" in
    Linux)
        if [ "$ROLE" = hive ]; then
            hive_services
            say "  skipped: happy-cli-daemon (the repoint step), happy-server-rs (the hive-server step), chats and their stdio MCP servers (the relaunch step), vaultwarden, agentgateway, the upstream happy-agent itself (not built from this repo; its browser MCP server is refreshed above)"
        else
            say "  no services from this repo here beyond happy-cli-daemon (the repoint step); skipped: anything else (the upstream happy-agent, llama-server: not built from this repo)"
        fi ;;
    Darwin)
        mac_services
        say "  skipped: com.happy.cli-daemon (the repoint step), com.happy.agent-daemon (the upstream happy-agent), livekit-server's own binary (Homebrew), other jobs (not from this repo)" ;;
    *) die "unsupported OS $(uname -s)" ;;
esac
if [ "$CONFIRM" = 1 ]; then say "  services: $CHANGED restarted, all healthy$([ "$DEFERRED" = 0 ] || echo "; $DEFERRED deferred: busy (left running)")"; else say "  services: $CHANGED would restart"; fi
