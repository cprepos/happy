# Desktop screens: VNC endpoints for the iOS viewer (addons)

The iOS desktop viewer speaks RFB 3.3/3.7/3.8 with **security type 2 (VNC
password)**. It accepts type 1 (none) only from a server that offers nothing
else, and no other type (`packages/happy-ios/Sources/HappyCore/VNC/RFB.swift`,
`RFBHandshake.run`). Each machine needs one endpoint per display that offers
type 2.

`probe.sh` in this folder is read-only:

    selfhost/screens/probe.sh 192.168.2.56          # security types on 5900-5903
    selfhost/screens/probe.sh 192.168.2.87 5900
    ssh prep-max 'bash -s -- --local' < selfhost/screens/probe.sh   # what a machine runs

## Findings (probed 2026-11-28 from prep-ml, read-only)

| Machine | Address | OS / session | VNC server | Port | Security types offered | Type 2 | Displays |
|---|---|---|---|---|---|---|---|
| prep-air | 192.168.2.56 | macOS 27.0.1, Apple M1 | Screen Sharing (`screensharingd`, launchd socket-activated) | 5900 | `RFB 003.889`: 30 (ARD), 33, 36, 31, 32, **2**, 35 | yes | 1: built-in Retina LCD, 2560x1600, main |
| prep-pro | 192.168.2.55 | macOS, fresh install | unknown | - | not reachable: no ARP reply, "No route to host" | unknown | unknown |
| prep-max | 192.168.2.87 | Fedora 45, GNOME Shell 51, **Wayland** (seat0 session 4, user `prep`) | gnome-remote-desktop 51.0 installed, **disabled**; no RealVNC, x11vnc, TigerVNC or wayvnc | none (5900 refused) | none | no | **0 connected**: every DRM connector on the four RTX 3090/3090 Ti cards is disconnected; Mutter reports no monitors |

prep-max details:

- `grdctl status`: VNC `Status: disabled`, `Port: 5900`, `Auth method: prompt`,
  `View-only: yes`, `Password: (empty)`. The user unit and the system unit
  `gnome-remote-desktop.service` are both disabled and inactive. RDP is disabled
  too (and its TLS certificate is invalid; not needed for VNC).
- gsettings `org.gnome.desktop.remote-desktop.vnc`: `encryption ['tls-anon']`,
  `screen-share-mode 'mirror-primary'`. With `tls-anon` the server wraps auth
  in anonymous TLS (type 18), which the iOS viewer does not speak; it must be
  `['none']` for a plain type 2 offer.
- firewalld zone `FedoraWorkstation` opens `1025-65535/tcp` plus ssh and
  samba-client. 5900 is inside that range, so it is already reachable from the
  LAN (confirmed by the probe after the change below). (An earlier note here
  said 5900 was below the range; that was wrong.)

## prep-air (macOS): nothing to do

Screen Sharing is on with "VNC viewers may control screen with password":
type 2 is in the offered list, and the viewer picks it over ARD (30). The
viewer answers the Apple banner `003.889` as 3.8, which the probe confirmed
Screen Sharing accepts.

- `launchctl print system/com.apple.screensharing` says `state = not running`;
  that is normal. launchd holds port 5900 and starts `screensharingd` on
  connect. `lsof` as a normal user does not show launchd's socket.
- The VNC password is at most **8 characters**: VNC auth uses only the first 8.
- One display. Screen Sharing serves all displays in one framebuffer;
  per-display selection is a later concern for a Mac with several.

## prep-pro (macOS, fresh install): enable the VNC password

It was unreachable during the probe, so its state is unknown. When it is up,
check with `probe.sh 192.168.2.55`. If type 2 is missing:

1. System Settings > General > Sharing > **Screen Sharing** on.
2. Click (i) next to Screen Sharing > **Computer Settings...** (on newer
   releases: Advanced / the options button) > turn on **VNC viewers may control
   screen with password** and set a password of up to 8 characters.
3. Allow access for "All users" or add the user who will sign in.
4. Check: `selfhost/screens/probe.sh 192.168.2.55 5900` shows `type 2 OK`.

Equivalent command (on prep-pro, as an admin; this changes settings, run it
only when the user asks):

    sudo /System/Library/CoreServices/RemoteManagement/ARDAgent.app/Contents/Resources/kickstart \
      -activate -configure -clientopts -setvnclegacy -vnclegacy yes \
      -setvncpw -vncpw '<8-char password>' -restart -agent -privs -all

On recent macOS, kickstart can turn the service on but may not grant control
without the Settings toggle; use the Settings steps first.

## prep-max (Fedora 45, GNOME Wayland): gnome-remote-desktop VNC

The session is GNOME on Wayland, so **x11vnc is out** (no X11 session; GNOME 50+
has no X11 session at all). **RealVNC Server is not installed**; on GNOME
Wayland its service mode needs extra setup and its default auth
(RealVNC-only, "SystemAuth") must be switched to `Authentication=VncAuth` before
our viewer can use it. The native option is **gnome-remote-desktop's VNC
backend**, already installed. It uses the desktop portal / Mutter screencast,
so it is the GNOME-supported way to share a Wayland session.

Steps, as `prep` inside the graphical session (they change settings; run them
only when the user asks):

    grdctl vnc set-auth-method password      # type 2; "prompt" is type 1 + an accept dialog on the desktop
    grdctl vnc set-password '<8-char password>'
    grdctl vnc disable-view-only             # currently view-only
    gsettings set org.gnome.desktop.remote-desktop.vnc encryption "['none']"   # now ['tls-anon']
    gsettings set org.gnome.desktop.remote-desktop.vnc screen-share-mode extend  # see "monitors" below
    grdctl vnc enable
    systemctl --user enable --now gnome-remote-desktop.service
    sudo firewall-cmd --permanent --zone=FedoraWorkstation --add-service=vnc-server   # 5900-5903/tcp
    sudo firewall-cmd --reload
    grdctl status                            # VNC: enabled, Auth method: password, View-only: no

Then from prep-ml: `selfhost/screens/probe.sh 192.168.2.87 5900` should show
`2=vnc-password -> type 2 OK`.

Notes:

- `grdctl` 51 has no VNC screen-share-mode or encryption subcommand; both are
  the gsettings keys above.
- The password lives in the user's GNOME keyring (libsecret). The keyring must
  be unlocked in the running session (it is with a normal or auto login that
  uses the same password). VNC auth uses at most 8 characters.
- gnome-remote-desktop's user-mode VNC shares the **logged-in** session only.
  When nobody is logged in there is nothing to show; the system-mode remote
  login (`grdctl --system`) is RDP only. A `grdctl --headless` daemon
  (`gnome-remote-desktop-headless.service`, installed) serves a separate
  headless GNOME session, not the seat0 desktop.

### Monitors on prep-max

No monitor is connected. In GNOME's default `mirror-primary` mode there is no
primary monitor to mirror, so a VNC client would get nothing useful. Options:

- **`extend` mode** (recommended for this headless box): gnome-remote-desktop
  creates a virtual monitor for the VNC client, sized to the client. This
  gives one display, `index 0`, on 5900.
- An HDMI/DP dummy plug on one of the GPUs gives a real monitor; then
  `mirror-primary` mirrors it.
- gnome-remote-desktop VNC serves **one stream per server** (the primary
  monitor in mirror mode, or one virtual monitor in extend mode). There is no
  per-monitor port. If prep-max later has several real monitors and the user
  wants each one separately, that needs a different server (for example
  RealVNC Server with `Authentication=VncAuth`, one display per port), which
  is not installed now. For phase 1, one `Screen` for prep-max: 192.168.2.87:5900.

### Done on prep-max (2026-11-28, as `prep` over ssh)

Old values and undo commands: `prep-max-before.addons.md`.

- `grdctl vnc set-auth-method password` (was `prompt`)
- `grdctl vnc disable-view-only` (was view-only)
- gsettings `encryption ['none']` (was `['tls-anon']`)
- gsettings `screen-share-mode 'extend'` (was `'mirror-primary'`; no monitor
  is connected, so a virtual monitor is the only framebuffer)
- `grdctl vnc enable`; `systemctl --user enable --now gnome-remote-desktop.service`
  (journal: `VNC server started`; listening on `*:5900`)
- firewalld: **not changed**. `sudo` on prep-max needs a password, and the
  zone's `1025-65535/tcp` rule already admits 5900. To name the service anyway:
  `sudo firewall-cmd --permanent --zone=FedoraWorkstation --add-service=vnc-server && sudo firewall-cmd --reload`
- **Password: not set, on purpose** (agents must not know it). The user sets it:

      ssh prep-max
      grdctl vnc set-password        # prompts; VNC uses at most 8 characters

  Until then the server offers type 2 but no password can succeed.

Verified from prep-ml:

    $ selfhost/screens/probe.sh 192.168.2.87 5900
    192.168.2.87:5900 RFB 003.008 types [2=vnc-password] -> type 2 OK

Login state (unchanged): lingering is on for `prep`; GDM has **no autologin**.
The seat0 Wayland session (session 4, tty2) is logged in and active but the
screen is **locked**, so the viewer will first see the lock screen and can
unlock it with the account password. After a reboot nobody is logged in until
someone signs in at the console (or autologin is turned on), and then the VNC
server has nothing to share. The keyring holding the VNC password is unlocked
by a normal password login; a screen lock does not relock it. Extend mode
with no physical monitor was not yet exercised end to end (needs the password).

## How the phone reaches them

The app never uses ssh. The phone opens the RFB stream through the happy-agent
workspace proxy on prep-ml: `CONNECT /v0/workspaces/<id>/proxy` (or
`/v0/networks/<id>/proxy`) via `BrowserTunnel.browserTunnel(...)`, with the
target authority `host:port`. The `happy-agent` container runs with
`--network host`, so it can dial any LAN destination prep-ml can reach.
prep-ml reaches prep-air:5900 directly (verified by the probe). The same route
carries prep-pro:5900 and prep-max:5900 once they listen. No port forwarding,
public exposure or extra relay is needed, and neither the happy-cli daemon nor
the bridge sits in the byte path.

## Security note

VNC password auth (type 2) is weak: a DES challenge-response with an 8-char
password, and **no encryption of the session**. Screen contents, keystrokes
and clipboard (including a pasted or typed device secret) travel in clear
RFB between prep-ml and the target machine. The protection is the tunnel: the
phone-to-prep-ml leg is the agent's authenticated, encrypted proxy, and the
prep-ml-to-target leg stays on the home LAN. Do not expose 5900 beyond the
LAN (no router forward), keep firewalld's opening to the LAN zone, and use a
VNC password that is not reused anywhere else. Any process running as the
desktop user on the target can still observe input; run agents as a separate
OS user from the viewed session.
