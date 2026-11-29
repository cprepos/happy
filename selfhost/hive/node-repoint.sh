# node-repoint.sh: point a node's daemon supervisor at ~/happy-hive/current and restart it (addons).
#
# Piped to the node by `make hive-repoint` as `ssh <node> /bin/bash -s`. bash 3.2 safe.
# Without HIVE_CONFIRM=1 it only prints the plan. With it:
#   1. copies the unit (Linux) or plist (macOS) to ~/happy/trash/<ts>_hive-repoint/ first,
#   2. rewrites the daemon's code path from ~/happy to ~/happy-hive/current,
#   3. stops every running daemon (the supervised one and any stray, unsupervised one) and
#      starts the supervised one again, then checks that the daemon now up is a new process,
#      is the supervisor's own, and runs HIVE_EXPECT_ID.
# Chats keep running: only daemon processes (`dist/index.mjs daemon start-sync`) are
# signalled, never a session. The daemon spawns chats detached (each its own process
# group) and does not stop them when it exits; the unit has KillMode=process, and
# launchctl bootout signals only the job's own process group.
#
# Why a stray daemon is stopped by pid: a daemon nobody supervises (one a CLI started on
# its own while the supervised one was down) holds the daemon lock, so a restart through
# the supervisor alone leaves it running: the new supervised daemon finds the lock taken
# and exits, and the old code keeps serving. On macOS launchctl kickstart -k only kills
# the job's process; a daemon outside the job (parent pid 1) survives it.
#
# HIVE_EXPECT_ID: the snapshot the restarted daemon must run; checked against the stamp
# of the code it started from. Then, for HIVE_TERMINAL_WATCH seconds (default 60), the daemon
# must stay up and the only one, and no session "started by: terminal" may reach it (a
# supervisor command line that starts chats instead of the daemon fails the repoint).
# HIVE_REPOINT_BIN=1 (the hive): also point ~/.local/bin/happy at current's bin/happy.mjs,
# so a terminal `happy` runs the same code (the old link is copied to the trash first).
# HIVE_NODE_NAME: the label for output (the ssh alias).
#
# A daemon on ~/happy-hive/current resolves the link at start (node realpaths its
# main module), so later rollouts that switch `current` take effect at the next
# repoint, which then is just the restart.

set -euo pipefail
CONFIRM="${HIVE_CONFIRM:-0}"
NODE_NAME="${HIVE_NODE_NAME:-$(hostname -s 2>/dev/null || hostname)}"
EXPECT="${HIVE_EXPECT_ID:-}"
say() { printf '[%s] %s\n' "$NODE_NAME" "$*"; }
die() { say "ERROR: $*"; exit 1; }

CUR="$HOME/happy-hive/current"
OLD_ROOT="$HOME/happy"
stamp_id() { sed -n 's/^ *"id": *"\([^"]*\)".*/\1/p' "$1/packages/happy-cli/dist/hive-stamp.json" 2>/dev/null | head -1; }
if [ "$CONFIRM" != "1" ] && [ -n "$EXPECT" ] && [ "$(stamp_id "$CUR")" != "$EXPECT" ]; then
    # A dry run ahead of the build step that makes current: plan against what it will be.
    say "~/happy-hive/current -> $(readlink "$CUR" 2>/dev/null || echo '(none yet)'); after the build step it will be $EXPECT"
else
    [ -f "$CUR/packages/happy-cli/dist/index.mjs" ] || die "$CUR/packages/happy-cli/dist/index.mjs missing: run make hive-rollout DRY_RUN=0 first"
    [ -f "$CUR/packages/happy-cli/dist/hive-stamp.json" ] || die "$CUR has no hive-stamp.json: not a finished hive build"
    [ -f "$CUR/.hive/done" ] || die "$CUR/.hive/done missing: the build there did not finish"
    [ -z "$EXPECT" ] || [ "$(stamp_id "$CUR")" = "$EXPECT" ] || die "~/happy-hive/current is $(stamp_id "$CUR"), not the expected $EXPECT"
    say "~/happy-hive/current -> $(readlink "$CUR")"
fi

TS="$(date +%Y%m%d_%H%M%S)"
TRASH="$OLD_ROOT/trash/${TS}_hive-repoint"

backup() {
    mkdir -p "$TRASH"
    cp -p "$1" "$TRASH/"
    printf 'Copy of %s taken by make hive-repoint on %s, before pointing it at %s.\nRestore: cp -p %s %s, then reload the supervisor.\n' \
        "$1" "$(date)" "$CUR" "$TRASH/$(basename "$1")" "$1" > "$TRASH/NOTE.txt"
    say "  backed up $1 -> $TRASH/"
}

# Every happy-cli daemon of this user, any code dir. Sessions run `dist/index.mjs claude|codex ...`
# and the bin wrapper runs `bin/happy.mjs daemon start-sync`: neither matches.
DAEMON_RE='packages/happy-cli/dist/index\.mjs daemon start-sync'
daemon_pids() { pgrep -u "$(id -u)" -f "$DAEMON_RE" 2>/dev/null | tr '\n' ' ' || true; }
alive() { kill -0 "$1" 2>/dev/null; }
is_daemon() { ps -o args= -p "$1" 2>/dev/null | grep -qE "$DAEMON_RE"; }
in_list() { case " $2 " in *" $1 "*) return 0 ;; esac; return 1; }
ppid_of() { ps -o ppid= -p "$1" 2>/dev/null | tr -d ' '; }

# stop_daemons PID...: SIGTERM each (only if it still is a daemon), wait up to 20 s, then SIGKILL.
# A daemon's exit never takes a chat with it: chats are their own process groups, and
# SIGKILL reaches only the pid it names.
STATE_FILE="${HAPPY_HOME_DIR:-$HOME/.happy}/daemon.control.json"
state_pid() { sed -n 's/^ *"pid": *\([0-9][0-9]*\).*/\1/p' "$STATE_FILE" 2>/dev/null | head -1; }
# cli_stop PID: `happy daemon stop` with that daemon's own node and code (its control server,
# a clean shutdown that releases the lock). Only for the daemon the state file names.
cli_stop() {
    local p="$1" args nodebin code
    [ "$(state_pid)" = "$p" ] || return 1
    args="$(ps -o args= -p "$p" 2>/dev/null)" || return 1
    nodebin="${args%% *}"
    case "$nodebin" in /*) ;; *) nodebin="$(command -v "$nodebin" 2>/dev/null || true)" ;; esac
    # A bare "node" came from the supervisor's PATH, which puts ~/happy/.node/bin first.
    [ -n "$nodebin" ] && [ -x "$nodebin" ] || nodebin="$HOME/happy/.node/bin/node"
    [ -x "$nodebin" ] || nodebin="${HIVE_NODE_FALLBACK:-}"
    [ -n "$nodebin" ] && [ -x "$nodebin" ] || return 1
    code="$(printf '%s\n' "$args" | sed -n 's#.* \([^ ]*/packages/happy-cli/dist/index\.mjs\) daemon start-sync.*#\1#p')"
    [ -f "$code" ] || return 1
    say "  happy daemon stop, with daemon pid $p's own code: $nodebin $code daemon stop"
    env -u HAPPY_DAEMON_SUPERVISOR "$nodebin" --no-warnings --no-deprecation "$code" daemon stop </dev/null 2>&1 | sed 's/^/          /' || true
}

stop_daemons() {
    local p left i
    for p in "$@"; do
        alive "$p" && is_daemon "$p" || continue
        cli_stop "$p" && ! alive "$p" && continue
        alive "$p" || continue
        say "  SIGTERM daemon pid $p ($(ps -o args= -p "$p" | cut -c1-120))"
        kill -TERM "$p" 2>/dev/null || true
    done
    for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
        left=""
        for p in "$@"; do alive "$p" && is_daemon "$p" && left="$left $p"; done
        [ -z "$left" ] && return 0
        sleep 1
    done
    for p in $left; do
        say "  daemon pid $p ignored SIGTERM for 20 s: SIGKILL (that pid only)"
        kill -KILL "$p" 2>/dev/null || true
    done
    sleep 1
    for p in $left; do alive "$p" && die "daemon pid $p is still running after SIGKILL"; done
    return 0
}

OLD_PIDS="$(daemon_pids)"

case "$(uname -s)" in
Linux)
    UNIT_NAME=happy-cli-daemon.service
    UNIT="$HOME/.config/systemd/user/$UNIT_NAME"
    [ -f "$UNIT" ] || die "$UNIT not found"
    OLD="$OLD_ROOT/packages/happy-cli/dist/index.mjs"
    NEW="$CUR/packages/happy-cli/dist/index.mjs"
    grep -q 'KillMode=process' "$UNIT" || die "$UNIT lacks KillMode=process: a restart would kill the chats; refusing"
    if grep -qF "$NEW" "$UNIT"; then
        say "  unit already runs $NEW: restart only"
        CHANGE=0
    elif grep -qF "$OLD" "$UNIT"; then
        CHANGE=1
    else
        die "$UNIT runs neither $OLD nor $NEW; refusing to guess"
    fi
    BIN_LINK="$HOME/.local/bin/happy"
    BIN_NEW="$CUR/packages/happy-cli/bin/happy.mjs"
    main_pid() { systemctl --user show -p MainPID --value "$UNIT_NAME" 2>/dev/null || echo 0; }
    OLD_MAIN="$(main_pid)"
    STRAYS=""
    for p in $OLD_PIDS; do [ "$p" = "$OLD_MAIN" ] || STRAYS="$STRAYS $p"; done
    if [ "$CONFIRM" != "1" ]; then
        [ "$CHANGE" = 1 ] && say "  would back up $UNIT to $TRASH/ and replace $OLD with $NEW in ExecStart"
        [ -n "$STRAYS" ] && say "  would SIGTERM the unsupervised daemon(s)$STRAYS first (they hold the daemon lock; chats are not signalled)"
        say "  would run: systemctl --user daemon-reload && systemctl --user restart $UNIT_NAME   (main pid ${OLD_MAIN:-0}; KillMode=process: chats keep running)"
        say "  would check: the unit's new main pid is a new daemon, the only one, runs ${EXPECT:-the stamped build in current}, stays up with no session started by terminal for ${HIVE_TERMINAL_WATCH:-60} s"
        if [ "${HIVE_REPOINT_BIN:-0}" = 1 ] && [ "$(readlink "$BIN_LINK" 2>/dev/null)" != "$BIN_NEW" ]; then
            say "  would copy the link $BIN_LINK (-> $(readlink "$BIN_LINK" 2>/dev/null || echo none)) to $TRASH/ and point it at $BIN_NEW"
        fi
        exit 0
    fi
    if [ "${HIVE_REPOINT_BIN:-0}" = 1 ] && [ "$(readlink "$BIN_LINK" 2>/dev/null)" != "$BIN_NEW" ]; then
        mkdir -p "$TRASH"
        [ -L "$BIN_LINK" ] || [ -e "$BIN_LINK" ] && cp -P "$BIN_LINK" "$TRASH/happy.link"
        printf 'Copy of the %s link (-> %s), taken by make hive-repoint on %s before pointing it at %s.\n' \
            "$BIN_LINK" "$(readlink "$BIN_LINK" 2>/dev/null || echo none)" "$(date)" "$BIN_NEW" >> "$TRASH/NOTE.txt"
        mkdir -p "$(dirname "$BIN_LINK")"
        ln -sfn "$BIN_NEW" "$BIN_LINK.hive-tmp" && mv -T "$BIN_LINK.hive-tmp" "$BIN_LINK"
        say "  $BIN_LINK -> $BIN_NEW"
    fi
    if [ "$CHANGE" = 1 ]; then
        backup "$UNIT"
        sed "s#$OLD#$NEW#g" "$UNIT" > "$UNIT.hive-tmp"
        grep -qF "$NEW" "$UNIT.hive-tmp" || die "rewrite failed"
        mv "$UNIT.hive-tmp" "$UNIT"
        say "  rewrote ExecStart in $UNIT"
        systemctl --user daemon-reload
    fi
    # shellcheck disable=SC2086
    [ -z "$STRAYS" ] || { say "  unsupervised daemon(s)$STRAYS hold the daemon lock: stopping them first"; stop_daemons $STRAYS; }
    systemctl --user restart "$UNIT_NAME"
    say "  restarted $UNIT_NAME (main pid was $OLD_MAIN)"
    # The supervised daemon is the unit's main process itself (ExecStart runs node dist/index.mjs).
    supervised_pid() { local m; m="$(main_pid)"; [ -n "$m" ] && [ "$m" != 0 ] && is_daemon "$m" && echo "$m" || true; }
    ;;
Darwin)
    LABEL=com.happy.cli-daemon
    DOMAIN="gui/$(id -u)"
    PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
    [ -f "$PLIST" ] || die "$PLIST not found"
    OLD="$OLD_ROOT/packages/happy-cli/bin/happy.mjs"
    NEW="$CUR/packages/happy-cli/bin/happy.mjs"
    # ProgramArguments must be exactly: <node> <bin/happy.mjs> daemon start-sync. An earlier
    # repoint used `plutil -replace ProgramArguments.1`, which on macOS inserts at the index
    # instead of replacing, leaving <node> NEW OLD daemon start-sync: the CLI then took OLD
    # for a prompt and the job exited 1 every 5 s. Both shapes are repaired here.
    # plutil prints JSON with "\/" for "/"; unescaped here so it compares as written.
    pl_args() { plutil -extract ProgramArguments json -o - "$1" | sed 's#\\/#/#g'; }
    ARGS_JSON="$(pl_args "$PLIST")"
    arg() { plutil -extract "ProgramArguments.$1" raw -o - "$PLIST" 2>/dev/null || true; }
    N=0
    while plutil -extract "ProgramArguments.$N" raw -o - "$PLIST" >/dev/null 2>&1; do N=$((N + 1)); done
    [ "$N" -ge 4 ] || die "ProgramArguments is $ARGS_JSON: fewer than 4 entries; refusing to guess"
    NODE_BIN="$(arg 0)"
    HIVE_NODE_FALLBACK="${HIVE_NODE_FALLBACK:-$NODE_BIN}"
    [ -n "$NODE_BIN" ] && [ "$(arg $((N - 2)))" = daemon ] && [ "$(arg $((N - 1)))" = start-sync ] \
        || die "ProgramArguments is $ARGS_JSON, not <node> <bin/happy.mjs> daemon start-sync; refusing to guess"
    i=1; MID=""
    while [ "$i" -lt $((N - 2)) ]; do
        a="$(arg "$i")"
        [ "$a" = "$OLD" ] || [ "$a" = "$NEW" ] || die "ProgramArguments.$i is '$a', neither $OLD nor $NEW; refusing to guess"
        MID="$MID $a"; i=$((i + 1))
    done
    WANT_JSON="[\"$NODE_BIN\",\"$NEW\",\"daemon\",\"start-sync\"]"
    if [ "$MID" = " $NEW" ]; then
        say "  plist already runs $NEW: restart only"
        CHANGE=0
    else
        CHANGE=1
    fi
    job_pid() { { launchctl print "$DOMAIN/$LABEL" 2>/dev/null || true; } | sed -n 's/^[[:space:]]*pid = \([0-9][0-9]*\)$/\1/p' | head -1; }
    job_state() { { launchctl print "$DOMAIN/$LABEL" 2>/dev/null || true; } | sed -n 's/^[[:space:]]*state = \(.*\)$/\1/p' | head -1; }
    JOB_PID="$(job_pid)"
    if [ "$CONFIRM" != "1" ]; then
        [ "$CHANGE" = 1 ] && say "  would back up $PLIST to $TRASH/ and set ProgramArguments (now $ARGS_JSON) to $WANT_JSON"
        say "  launchd job $LABEL: $(job_state | grep . || echo 'not loaded'), job pid ${JOB_PID:-none}; daemon pid(s) now: ${OLD_PIDS:-none}"
        say "  would run: launchctl bootout $DOMAIN/$LABEL; stop the daemon pid(s) ${OLD_PIDS:-(none)} with their own 'daemon stop', then SIGTERM if still up (never a chat); launchctl bootstrap $DOMAIN $PLIST"
        say "  would check: a new daemon pid, a child of the job's process, the only daemon, runs ${EXPECT:-the stamped build in current}, stays up with no session started by terminal for ${HIVE_TERMINAL_WATCH:-60} s"
        exit 0
    fi
    if [ "$CHANGE" = 1 ]; then
        backup "$PLIST"
        cp -p "$PLIST" "$PLIST.hive-tmp"
        plutil -replace ProgramArguments -json "$WANT_JSON" "$PLIST.hive-tmp"
        plutil -lint "$PLIST.hive-tmp" >/dev/null
        GOT_JSON="$(pl_args "$PLIST.hive-tmp")"
        [ "$GOT_JSON" = "$WANT_JSON" ] || die "ProgramArguments rewrite gave $GOT_JSON, not $WANT_JSON (the plist is unchanged)"
        mv "$PLIST.hive-tmp" "$PLIST"
        say "  set ProgramArguments in $PLIST to $WANT_JSON"
    fi
    # bootout stops the job's own process group (the wrapper and the daemon it runs). A daemon
    # outside the job is stopped by pid; either way the chats, in their own groups, keep running.
    launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
    # shellcheck disable=SC2086
    stop_daemons $OLD_PIDS $(daemon_pids)
    # bootstrap right after bootout can fail with EIO while launchd tears the old job down.
    ok=0
    for _ in 1 2 3 4 5; do launchctl bootstrap "$DOMAIN" "$PLIST" 2>/dev/null && { ok=1; break; }; sleep 2; done
    [ "$ok" = 1 ] || die "launchctl bootstrap $DOMAIN $PLIST failed 5 times (the backup, if any, is in $TRASH/)"
    say "  restarted $LABEL (bootout, old daemon(s) ${OLD_PIDS:-none} stopped, bootstrap)"
    # The supervised daemon is the job's child: bin/happy.mjs runs dist/index.mjs with execFileSync.
    supervised_pid() {
        local j p
        j="$(job_pid)"
        [ -n "$j" ] || return 0
        is_daemon "$j" && { echo "$j"; return 0; }
        for p in $(daemon_pids); do [ "$(ppid_of "$p")" = "$j" ] && { echo "$p"; return 0; }; done
        return 0
    }
    ;;
*) die "unsupported OS $(uname -s)" ;;
esac

# The new daemon takes a few seconds to claim the lock and write its state.
pid=""
for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do
    sleep 5
    pid="$(supervised_pid)"
    [ -n "$pid" ] && ! in_list "$pid" "$OLD_PIDS" && break
    pid=""
done
[ -n "$pid" ] || die "no new supervised daemon after 60 s (daemon pid(s) now: $(daemon_pids)); check the supervisor log (the backup, if any, is in $TRASH/)"
say "  daemon now pid $pid (was ${OLD_PIDS:-none}): $(ps -o args= -p "$pid" | cut -c1-160)"
others=""
for p in $(daemon_pids); do [ "$p" = "$pid" ] || others="$others $p"; done
[ -z "$others" ] || die "another daemon runs beside the supervised pid $pid:$others ($(for p in $others; do ps -o args= -p "$p" | cut -c1-120; done))"
# What it runs: the stamp of the code dir in its command line, resolved.
code="$(ps -o args= -p "$pid" | sed -n 's#.* \([^ ]*\)/packages/happy-cli/[^ ]*\.mjs .*#\1#p' | head -1)"
real="$(cd "$code" 2>/dev/null && pwd -P || echo "$code")"
got="$(stamp_id "$real")"
say "  runs $real, stamp ${got:-none}"
[ -z "$EXPECT" ] || [ "$got" = "$EXPECT" ] || die "the daemon runs ${got:-an unstamped build}, not $EXPECT"
# Then watch it for HIVE_TERMINAL_WATCH seconds (default 60): it must stay up, stay the only
# daemon, and no session "started by: terminal" may reach it. A broken supervisor command line
# (the plist bug above) shows up exactly so: the job runs the CLI as a chat, which registers
# with the daemon and exits, and the supervisor starts it again every few seconds.
WATCH="${HIVE_TERMINAL_WATCH:-60}"
LOGF=""
for _ in 1 2 3 4 5 6 7 8 9 10; do
    [ "$(state_pid)" = "$pid" ] && LOGF="$(sed -n 's/^ *"daemonLogPath": *"\([^"]*\)".*/\1/p' "$STATE_FILE" | head -1)"
    [ -n "$LOGF" ] && [ -f "$LOGF" ] && break
    LOGF=""; sleep 1
done
[ -n "$LOGF" ] || die "daemon pid $pid wrote no state with its log path to $STATE_FILE"
terminal_sessions() { grep -c 'Session webhook: .* started by: terminal' "$LOGF" 2>/dev/null || true; }
base="$(terminal_sessions)"
say "  watching daemon pid $pid for ${WATCH} s (log $LOGF): it stays up, the only daemon, and no session started by terminal arrives"
t=0
while [ "$t" -lt "$WATCH" ]; do
    sleep 5; t=$((t + 5))
    alive "$pid" || die "daemon pid $pid exited within $t s of starting; check the supervisor log"
    [ "$(supervised_pid)" = "$pid" ] || die "daemon pid $pid is no longer the supervised daemon after $t s (now: $(daemon_pids))"
    n="$(terminal_sessions)"
    if [ "${n:-0}" -gt "${base:-0}" ]; then
        grep 'Session webhook: .* started by: terminal' "$LOGF" | tail -3 | cut -c1-200 | sed 's/^/          /'
        die "$((n - base)) session(s) started by terminal reached daemon pid $pid within $t s of the restart: the supervisor's command line may be starting chats (check ProgramArguments / ExecStart); if one was you in a terminal, rerun"
    fi
done
others=""
for p in $(daemon_pids); do [ "$p" = "$pid" ] || others="$others $p"; done
[ -z "$others" ] || die "another daemon runs beside the supervised pid $pid:$others"
say "  daemon pid $pid still up after $WATCH s, the only daemon, supervised, no session started by terminal"
