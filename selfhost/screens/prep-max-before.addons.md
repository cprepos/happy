# prep-max VNC: values before the 2026-11-28 change (addons)

Recorded over ssh as `prep` (uid 1000) before each change, so every step can
be undone. Machine: prep-max 192.168.2.87, Fedora 45, GNOME 51 Wayland,
seat0 session 4 (tty2, active, screen locked: `LockedHint=yes`).

| Setting | Before | Undo command |
|---|---|---|
| `grdctl` VNC auth method (gsettings `auth-method`) | `prompt` | `grdctl vnc set-auth-method prompt` |
| `grdctl` VNC view-only (gsettings `view-only`) | `yes` (`true`) | `grdctl vnc enable-view-only` |
| gsettings `org.gnome.desktop.remote-desktop.vnc encryption` | `['tls-anon']` | `gsettings set org.gnome.desktop.remote-desktop.vnc encryption "['tls-anon']"` |
| gsettings `org.gnome.desktop.remote-desktop.vnc screen-share-mode` | `'mirror-primary'` | `gsettings set org.gnome.desktop.remote-desktop.vnc screen-share-mode mirror-primary` |
| `grdctl` VNC status (gsettings `enable`) | `disabled` (`false`) | `grdctl vnc disable` |
| VNC password | `(empty)` | `grdctl vnc clear-password` |
| VNC port / negotiate-port | `5900` / `false` | unchanged |
| user unit `gnome-remote-desktop.service` | `disabled`, `inactive` | `systemctl --user disable --now gnome-remote-desktop.service` |
| system unit `gnome-remote-desktop.service` | `disabled` | unchanged |
| firewalld active zone | `FedoraWorkstation` (default, active; enp36s0f0, wlp38s0) | - |
| firewalld runtime services | `dhcpv6-client samba-client ssh` | `sudo firewall-cmd --permanent --zone=FedoraWorkstation --remove-service=vnc-server && sudo firewall-cmd --reload` |
| firewalld ports | `1025-65535/udp 1025-65535/tcp` | unchanged |
| RDP | disabled (cert invalid) | unchanged |

Login state (not changed):

- Lingering: `Linger=yes` for `prep` (`/var/lib/systemd/linger/prep` exists).
- GDM autologin: none; `/etc/gdm/custom.conf` has empty `[daemon]`, no
  `AutomaticLoginEnable`.
- Monitors: all 18 DRM connectors on card0-card3 `disconnected`.

Raw `gsettings list-recursively org.gnome.desktop.remote-desktop.vnc` before:

    auth-method 'prompt'
    enable false
    encryption ['tls-anon']
    negotiate-port false
    port uint16 5900
    screen-share-mode 'mirror-primary'
    view-only true

## After (2026-11-28)

auth-method 'password', view-only false, encryption ['none'],
screen-share-mode 'extend', enable true, password still empty; user unit
enabled + active. firewalld not changed (sudo needs a password; 5900 is
already inside the open 1025-65535/tcp range).
