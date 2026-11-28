#!/usr/bin/env bash
# Read-only probe of VNC endpoints for the desktop viewer (addons).
#
#   probe.sh HOST [PORT...]   RFB security types offered on HOST (default 5900-5903)
#   probe.sh --local          what this machine runs (macOS or Linux); changes nothing
#
# The remote check reads the server's version, answers "RFB 003.008" and
# prints the security types it offers, then hangs up before authenticating.
# Type 2 (VNC password) is the one the iOS viewer speaks.
set -u

rfb_types() {
  python3 -I - "$@" <<'PY'
import socket, sys
names = {0: "invalid", 1: "none", 2: "vnc-password", 5: "RA2", 6: "RA2ne", 16: "tight",
         18: "TLS", 19: "VeNCrypt", 30: "apple-ARD", 31: "apple", 32: "apple",
         33: "apple-kerberos", 35: "apple", 36: "apple"}
host = sys.argv[1]
for port in map(int, sys.argv[2:]):
    try:
        s = socket.create_connection((host, port), 4); s.settimeout(4)
        banner = s.recv(12)
        s.sendall(b"RFB 003.008\n")
        n = s.recv(1)
        if not n:
            print(f"{host}:{port} {banner!r} closed after version"); continue
        n = n[0]
        if n == 0:
            ln = int.from_bytes(s.recv(4), "big")
            print(f"{host}:{port} {banner!r} refused: {s.recv(ln)!r}"); continue
        t = b""
        while len(t) < n:
            t += s.recv(n - len(t))
        desc = ", ".join(f"{x}={names.get(x, '?')}" for x in t)
        ok = "type 2 OK" if 2 in t else "NO type 2"
        print(f"{host}:{port} {banner.decode(errors='replace').strip()} types [{desc}] -> {ok}")
        s.close()
    except Exception as e:
        print(f"{host}:{port} {type(e).__name__}: {e}")
PY
}

local_macos() {
  sw_vers
  echo "--- launchd screensharing (socket-activated: 'not running' is normal while idle)"
  launchctl print system/com.apple.screensharing 2>&1 | sed -n '1,6p'
  echo "--- listeners on 5900 (needs sudo to see launchd's socket)"
  lsof -nP -iTCP:5900 -sTCP:LISTEN 2>&1
  echo "--- displays"
  system_profiler SPDisplaysDataType 2>/dev/null | sed -n '/Displays:/,$p'
}

local_linux() {
  cat /etc/os-release 2>/dev/null | grep -E '^PRETTY_NAME='
  echo "--- sessions"
  for s in $(loginctl list-sessions --no-legend | awk '{print $1}'); do
    echo "$s $(loginctl show-session "$s" -p Name -p Type -p Class -p Seat -p State --value | tr '\n' ' ')"
  done
  pid=$(pgrep -u "$(id -u)" -x gnome-shell | head -1)
  [ -n "$pid" ] && tr '\0' '\n' < /proc/"$pid"/environ | grep -E '^XDG_(SESSION_TYPE|CURRENT_DESKTOP)='
  echo "--- packages"
  rpm -q realvnc-vnc-server gnome-remote-desktop x11vnc tigervnc-server wayvnc 2>/dev/null \
    || dpkg -l realvnc-vnc-server gnome-remote-desktop x11vnc tigervnc-standalone-server wayvnc 2>/dev/null | grep '^ii'
  echo "--- listeners 59xx"
  ss -ltn 2>/dev/null | grep -E ':59[0-9][0-9]\b'
  echo "--- gnome-remote-desktop"
  systemctl --user is-active gnome-remote-desktop 2>&1
  command -v grdctl >/dev/null && grdctl status 2>/dev/null | sed -n '/^VNC:/,$p'
  echo "--- monitors"
  for f in /sys/class/drm/card*-*/status; do echo "$(basename "$(dirname "$f")") $(cat "$f")"; done
  command -v xrandr >/dev/null && [ -n "${DISPLAY:-}" ] && xrandr --listmonitors
  echo "--- firewalld"
  command -v firewall-cmd >/dev/null && firewall-cmd --list-all 2>&1 | grep -E 'services|ports'
}

if [ "${1:-}" = "--local" ]; then
  case "$(uname -s)" in
    Darwin) local_macos ;;
    Linux) local_linux ;;
    *) echo "unsupported OS"; exit 1 ;;
  esac
elif [ -n "${1:-}" ]; then
  host=$1; shift
  [ $# -eq 0 ] && set -- 5900 5901 5902 5903
  rfb_types "$host" "$@"
else
  sed -n '2,9p' "$0"; exit 2
fi
