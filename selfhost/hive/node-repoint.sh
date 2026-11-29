# node-repoint.sh: point a node's daemon supervisor at ~/happy-hive/current and restart it (addons).
#
# Piped to the node by `make hive-repoint` as `ssh <node> /bin/bash -s`. bash 3.2 safe.
# Without HIVE_CONFIRM=1 it only prints the plan. With it:
#   1. copies the unit (Linux) or plist (macOS) to ~/happy/trash/<ts>_hive-repoint/ first,
#   2. rewrites the daemon's code path from ~/happy to ~/happy-hive/current,
#   3. restarts the daemon through its supervisor. Chats keep running: the unit has
#      KillMode=process, and on macOS the daemon spawns chats detached (own process
#      group), so neither systemctl nor launchctl bootout signals them.
#
# HIVE_EXPECT_ID: the snapshot the restarted daemon must run; checked against the stamp
# of the code it started from, and the daemon must still be up 15 s later.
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
    if [ "$CONFIRM" != "1" ]; then
        [ "$CHANGE" = 1 ] && say "  would back up $UNIT to $TRASH/ and replace $OLD with $NEW in ExecStart"
        say "  would run: systemctl --user daemon-reload && systemctl --user restart $UNIT_NAME   (KillMode=process: chats keep running)"
        say "  would check: the new daemon runs ${EXPECT:-the stamped build in current} and is still up 15 s later"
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
    old_pid="$(systemctl --user show -p MainPID --value "$UNIT_NAME")"
    systemctl --user restart "$UNIT_NAME"
    say "  restarted $UNIT_NAME (main pid was $old_pid)"
    ;;
Darwin)
    LABEL=com.happy.cli-daemon
    PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
    [ -f "$PLIST" ] || die "$PLIST not found"
    OLD="$OLD_ROOT/packages/happy-cli/bin/happy.mjs"
    NEW="$CUR/packages/happy-cli/bin/happy.mjs"
    ARG1="$(plutil -extract ProgramArguments.1 raw -o - "$PLIST")"
    if [ "$ARG1" = "$NEW" ]; then
        say "  plist already runs $NEW: restart only"
        CHANGE=0
    elif [ "$ARG1" = "$OLD" ]; then
        CHANGE=1
    else
        die "ProgramArguments.1 is '$ARG1', neither $OLD nor $NEW; refusing to guess"
    fi
    if [ "$CONFIRM" != "1" ]; then
        [ "$CHANGE" = 1 ] && say "  would back up $PLIST to $TRASH/ and set ProgramArguments.1 to $NEW"
        if [ "$CHANGE" = 1 ]; then
            say "  would run: launchctl bootout gui/$(id -u)/$LABEL; launchctl bootstrap gui/$(id -u) $PLIST"
        else
            say "  would run: launchctl kickstart -k gui/$(id -u)/$LABEL"
        fi
        exit 0
    fi
    if [ "$CHANGE" = 1 ]; then
        backup "$PLIST"
        cp -p "$PLIST" "$PLIST.hive-tmp"
        plutil -replace ProgramArguments.1 -string "$NEW" "$PLIST.hive-tmp"
        plutil -lint "$PLIST.hive-tmp" >/dev/null
        mv "$PLIST.hive-tmp" "$PLIST"
        say "  set ProgramArguments.1 in $PLIST"
        launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
        launchctl bootstrap "gui/$(id -u)" "$PLIST"
    else
        launchctl kickstart -k "gui/$(id -u)/$LABEL"
    fi
    say "  restarted $LABEL"
    ;;
*) die "unsupported OS $(uname -s)" ;;
esac

# The new daemon takes a few seconds to claim the lock and write its state.
for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do
    sleep 5
    # Linux shows the current/ path it was given; macOS's bin wrapper execs the realpath.
    pid="$(pgrep -f "happy-hive/[^ ]*/packages/happy-cli/dist/index.mjs daemon start-sync" 2>/dev/null | head -1 || true)"
    [ -n "$pid" ] && break
done
[ -n "$pid" ] || die "no daemon on $CUR after 60 s; check the supervisor log (the backup is in $TRASH/)"
say "  daemon now pid $pid: $(ps -o args= -p "$pid" | cut -c1-160)"
# What it runs: the stamp of the code dir in its command line, resolved.
code="$(ps -o args= -p "$pid" | sed -n 's#.* \([^ ]*\)/packages/happy-cli/[^ ]*\.mjs .*#\1#p' | head -1)"
real="$(cd "$code" 2>/dev/null && pwd -P || echo "$code")"
got="$(stamp_id "$real")"
say "  runs $real, stamp ${got:-none}"
[ -z "$EXPECT" ] || [ "$got" = "$EXPECT" ] || die "the daemon runs ${got:-an unstamped build}, not $EXPECT"
sleep 15
kill -0 "$pid" 2>/dev/null || die "daemon pid $pid exited within 15 s of starting; check the supervisor log"
say "  daemon pid $pid still up after 15 s"

