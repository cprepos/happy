#!/bin/bash
# Double-click to install (or update) the Happy Agent daemon as a login
# service on this Mac, set up the same way as on prep-ml:
#   - binary in ~/opt/happy-agent/happy-agent: the darwin-arm64 binary built
#     from this repository's packages/happy-agent (make -C selfhost agent-build
#     TARGET=darwin-arm64), never a download; its version must match
#     selfhost/happy-agent/VERSION
#   - HAPPY_HOME_DIR=~/.local/share/happy-agent/.happy, a symlink to ~/.happy,
#     so it shares happy-cli's sign-in and keeps its data in ~/.happy/agent,
#     while its public "happy" folder lands in ~/.local/share/happy-agent/happy
#     instead of ~/happy (the git repo)
#   - launchd agent com.happy.agent-daemon running `happy-agent run`,
#     started at login and relaunched if it crashes
# The binary is taken from HAPPY_AGENT_BINARY if set, else from
# packages/happy-agent/packages/happy-agent/dist/bin/happy-agent-darwin-arm64
# in the repository this script is in. The old binary is moved, not deleted,
# to ~/happy/trash/<timestamp>_happy-agent-daemon/.
# It lets the Happy app's in-app browser open this Mac's localhost and LAN
# URLs without a VPN. Safe to re-run. No admin needed.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
VERSION_FILE="$REPO_ROOT/selfhost/happy-agent/VERSION"
VERSION="$(tr -d '[:space:]' < "$VERSION_FILE" 2>/dev/null)"
LABEL="com.happy.agent-daemon"
DEST="$HOME/opt/happy-agent"
BIN="$DEST/happy-agent"
AGENT_HOME="$HOME/.local/share/happy-agent"
HAPPY_HOME="$AGENT_HOME/.happy"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG_DIR="$HOME/Library/Logs/happy-agent"
TRASH="$HOME/happy/trash"
export PATH="/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"

finish() { echo ""; read -n 1 -s -r -p "Press any key to close this window..."; echo; exit "${1:-0}"; }
if [ -z "$VERSION" ]; then
    echo "Stopped: no version in $VERSION_FILE."
    finish 1
fi

echo "==> Happy Agent daemon installer ($(scutil --get ComputerName 2>/dev/null || hostname)), v$VERSION"
echo ""

# 1. This Mac must already be linked by happy-cli (Install Happy Service.command).
if [ ! -f "$HOME/.happy/access.key" ] || [ ! -f "$HOME/.happy/settings.json" ]; then
    echo "Stopped: ~/.happy isn't set up. Run 'Install Happy Service.command' first."
    finish 1
fi
SERVER_URL="$(sed -n 's/.*"serverUrl"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$HOME/.happy/settings.json" | head -1)"
if [ -z "$SERVER_URL" ]; then
    echo "Stopped: no serverUrl in ~/.happy/settings.json."
    finish 1
fi
echo "    Server: $SERVER_URL"

# 2. The binary built from this repository, checked before anything is stopped.
case "$(uname -m)" in
    arm64) asset_arch="darwin-arm64" ;;
    *) echo "Unsupported CPU: $(uname -m) (only darwin-arm64 is built)"; finish 1 ;;
esac
new_bin="${HAPPY_AGENT_BINARY:-$REPO_ROOT/packages/happy-agent/packages/happy-agent/dist/bin/happy-agent-$asset_arch}"
echo ""
echo "==> Checking $new_bin..."
if [ ! -x "$new_bin" ]; then
    echo "Stopped: no built binary at $new_bin."
    echo "Build it with: make -C selfhost agent-build TARGET=$asset_arch"
    finish 1
fi
xattr -d com.apple.quarantine "$new_bin" 2>/dev/null || true
got="$("$new_bin" --version 2>/dev/null)"
if [ "$got" != "Happy Agent $VERSION" ]; then
    echo "Stopped: the binary says '$got', expected 'Happy Agent $VERSION'. Nothing installed."
    finish 1
fi
codesign --verify --strict "$new_bin" 2>/dev/null || { echo "Stopped: the binary's signature does not verify. Nothing installed."; finish 1; }
echo "    $got"

# 3. Stop the running service before replacing its binary.
echo ""
echo "==> Stopping any running Happy Agent service..."
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
sleep 2

# 4. Install the binary, moving the old one to ~/happy/trash.
mkdir -p "$DEST"
cp "$new_bin" "$BIN.new" && chmod +x "$BIN.new" || { echo "Install failed; the old binary is untouched."; finish 1; }
if [ -e "$BIN" ]; then
    old_dir="$TRASH/$(date +%Y%m%d_%H%M%S)_happy-agent-daemon"
    mkdir -p "$old_dir" && mv "$BIN" "$old_dir/happy-agent" || { echo "Moving the old binary to $old_dir failed; nothing replaced."; finish 1; }
    printf '%s\n' "# Happy Agent binary replaced by install-happy-agent-daemon.command" \
        "" "Moved from $BIN on $(date). It was: $("$old_dir/happy-agent" --version 2>/dev/null || echo unknown)." \
        "Replaced by $new_bin ($got). To go back: stop $LABEL, move it back to $BIN, start it." > "$old_dir/NOTE.md"
    echo "    Old binary moved to $old_dir"
fi
mv -f "$BIN.new" "$BIN" || { echo "Install failed."; finish 1; }
xattr -d com.apple.quarantine "$BIN" 2>/dev/null || true
echo "    Installed $BIN"

# 5. Home directory: ~/.local/share/happy-agent/.happy -> ~/.happy
mkdir -p "$AGENT_HOME" "$LOG_DIR"
if [ -L "$HAPPY_HOME" ]; then
    :
elif [ -e "$HAPPY_HOME" ]; then
    echo "Stopped: $HAPPY_HOME exists and isn't a symlink to ~/.happy. Nothing else was changed."
    finish 1
else
    ln -s "$HOME/.happy" "$HAPPY_HOME"
fi

# 6. The launchd agent.
mkdir -p "$(dirname "$PLIST")"
cat > "$PLIST" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
  "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$BIN</string>
        <string>run</string>
    </array>
    <key>EnvironmentVariables</key>
    <dict>
        <key>HOME</key>
        <string>$HOME</string>
        <key>PATH</key>
        <string>$HOME/.local/bin:$HOME/.bun/bin:$HOME/happy/.node/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
        <key>HAPPY_HOME_DIR</key>
        <string>$HAPPY_HOME</string>
        <key>HAPPY_SERVER_URL</key>
        <string>$SERVER_URL</string>
    </dict>
    <key>WorkingDirectory</key>
    <string>$AGENT_HOME</string>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <dict>
        <key>SuccessfulExit</key>
        <false/>
    </dict>
    <key>ThrottleInterval</key>
    <integer>10</integer>
    <key>StandardOutPath</key>
    <string>$LOG_DIR/stdout.log</string>
    <key>StandardErrorPath</key>
    <string>$LOG_DIR/stderr.log</string>
</dict>
</plist>
PLIST
chmod 600 "$PLIST"
launchctl bootstrap "gui/$(id -u)" "$PLIST" || { echo "launchctl bootstrap failed."; finish 1; }

# 7. Verify.
echo ""
echo "==> Checking..."
sleep 8
if launchctl print "gui/$(id -u)/$LABEL" 2>/dev/null | grep -q "state = running"; then
    echo "OK: Happy Agent is running and will start again after every restart."
    launchctl print "gui/$(id -u)/$LABEL" | grep -E '^[[:space:]]+pid =' | head -1
else
    echo "The service did not stay up. Last log lines:"
    tail -20 "$LOG_DIR/stderr.log" "$LOG_DIR/stdout.log" 2>/dev/null
    finish 1
fi
echo ""
echo "Logs: $LOG_DIR"
tail -5 "$LOG_DIR/stdout.log" 2>/dev/null
finish 0
