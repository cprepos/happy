/**
 * Linux desktops: RealVNC Server, gnome-remote-desktop's VNC backend, or
 * x11vnc on an X11 session, whichever is running, picked internally.
 *
 * Read-only: listening sockets on 5900-5910 from /proc/net/tcp{,6}, the VNC
 * server processes from /proc/<pid>/comm, then one RFB greeting per port for
 * the security types. One Screen per listening port.
 */

import { readFileSync, readdirSync, readlinkSync } from 'fs';
import { logger } from '@/ui/logger';
import { primaryLanIPv4 } from './lanAddress';
import { authFromSecurityTypes, probeRfb } from './rfbProbe';
import type { Screen, ScreenProvider } from './types';

const FIRST_PORT = 5900;
const LAST_PORT = 5910;
const TCP_LISTEN = '0A';

/** Where a socket is bound: every address, loopback only, or one address. */
type Bind = { kind: 'any' } | { kind: 'loopback' } | { kind: 'address'; address: string };

interface Listener { port: number; bind: Bind; inodes: Set<string> }

/**
 * VNC servers by /proc/<pid>/comm, which the kernel cuts at 15 characters
 * (gnome-remote-desktop-daemon reads `gnome-remote-de`).
 */
const SERVERS: { label: string; match: (comm: string) => boolean }[] = [
  { label: 'RealVNC', match: (c) => c.startsWith('vncserver-x11') || c === 'vncserver' || c === 'vncagent' },
  { label: 'GNOME Remote Desktop', match: (c) => c.startsWith('gnome-remote-de') },
  { label: 'x11vnc', match: (c) => c === 'x11vnc' },
  { label: 'TigerVNC', match: (c) => c === 'Xvnc' || c === 'Xtigervnc' || c === 'x0vncserver' || c === 'w0vncserver' },
];

function readText(path: string): string | null {
  try { return readFileSync(path, 'utf8'); } catch { return null; }
}

/** `0100007F` (little-endian hex) -> `127.0.0.1`. */
function ipv4FromHex(hex: string): string {
  return [hex.slice(6, 8), hex.slice(4, 6), hex.slice(2, 4), hex.slice(0, 2)].map((b) => parseInt(b, 16)).join('.');
}

function bindOf(hex: string): Bind {
  if (hex.length === 8) {
    const address = ipv4FromHex(hex);
    if (address === '0.0.0.0') return { kind: 'any' };
    return address.startsWith('127.') ? { kind: 'loopback' } : { kind: 'address', address };
  }
  // IPv6, as four little-endian u32 words.
  if (/^0+$/.test(hex)) return { kind: 'any' };
  if (hex === '00000000000000000000000001000000') return { kind: 'loopback' };
  if (hex.startsWith('0000000000000000FFFF0000')) return bindOf(hex.slice(24));
  // A specific IPv6 address: the proxy reaches the machine over IPv4.
  return { kind: 'any' };
}

/** Listening TCP sockets in the VNC port range, merged across IPv4 and IPv6. */
export function vncListeners(tables: string[] = [readText('/proc/net/tcp') ?? '', readText('/proc/net/tcp6') ?? '']): Listener[] {
  const byPort = new Map<number, Listener>();
  for (const table of tables) {
    for (const line of table.split('\n').slice(1)) {
      const fields = line.trim().split(/\s+/);
      if (fields.length < 10 || fields[3] !== TCP_LISTEN) continue;
      const [addressHex, portHex] = fields[1].split(':');
      const port = parseInt(portHex, 16);
      if (!(port >= FIRST_PORT && port <= LAST_PORT)) continue;
      const bind = bindOf(addressHex);
      const known = byPort.get(port);
      if (!known) {
        byPort.set(port, { port, bind, inodes: new Set([fields[9]]) });
        continue;
      }
      known.inodes.add(fields[9]);
      // The widest bind wins: any > one address > loopback.
      if (bind.kind === 'any' || (bind.kind === 'address' && known.bind.kind === 'loopback')) known.bind = bind;
    }
  }
  return [...byPort.values()].sort((a, b) => a.port - b.port);
}

/** Running VNC server processes: pid -> label. */
function vncProcesses(): Map<string, string> {
  const found = new Map<string, string>();
  let pids: string[] = [];
  try { pids = readdirSync('/proc').filter((name) => /^\d+$/.test(name)); } catch { return found; }
  for (const pid of pids) {
    const comm = readText(`/proc/${pid}/comm`)?.trim();
    const server = comm ? SERVERS.find((s) => s.match(comm)) : undefined;
    if (server) found.set(pid, server.label);
  }
  return found;
}

/**
 * Which server owns each socket inode, from /proc/<pid>/fd. Only readable for
 * our own processes (or as root): a system-wide RealVNC or a headless
 * gnome-remote-desktop runs as another user, and its screen then goes
 * unlabelled. No guessing from "the one server running": containers (the
 * live browser's x11vnc) share this /proc and would be named wrongly.
 */
function ownersOf(processes: Map<string, string>): Map<string, string> {
  const owners = new Map<string, string>();
  for (const [pid, label] of processes) {
    let fds: string[] = [];
    try { fds = readdirSync(`/proc/${pid}/fd`); } catch { continue; }
    for (const fd of fds) {
      try {
        const m = /^socket:\[(\d+)\]$/.exec(readlinkSync(`/proc/${pid}/fd/${fd}`));
        if (m) owners.set(m[1], label);
      } catch { /* fd closed meanwhile */ }
    }
  }
  return owners;
}

export class LinuxScreenProvider implements ScreenProvider {
  readonly id = 'linux';

  async detect(): Promise<Screen[]> {
    try {
      const listeners = vncListeners().filter((l) => {
        // The proxy reaches this machine over the LAN; a loopback-only server is out of its reach.
        if (l.bind.kind === 'loopback') logger.debug(`[SCREENS] VNC on ${l.port} listens on loopback only; not published`);
        return l.bind.kind !== 'loopback';
      });
      if (listeners.length === 0) return [];

      const processes = vncProcesses();
      const owners = ownersOf(processes);
      const lan = primaryLanIPv4();

      const probed = await Promise.all(listeners.map(async (listener) => {
        const probeHost = listener.bind.kind === 'address' ? listener.bind.address : '127.0.0.1';
        return { listener, probe: await probeRfb(probeHost, listener.port) };
      }));

      const screens: Screen[] = [];
      for (const { listener, probe } of probed) {
        if (probe.kind !== 'rfb') {
          logger.debug(`[SCREENS] Port ${listener.port} answered ${probe.kind}; not published`);
          continue;
        }
        const auth = authFromSecurityTypes(probe.securityTypes);
        if (!auth) {
          // e.g. RealVNC Server's default RealVNC-only authentication.
          logger.debug(`[SCREENS] Port ${listener.port} offers only security types [${probe.securityTypes.join(',')}]; not published`);
          continue;
        }
        const label = [...listener.inodes].map((inode) => owners.get(inode)).find(Boolean);
        const index = screens.length + 1;
        screens.push({
          id: `vnc-${listener.port}`,
          name: label ? `Display ${index} (${label})` : `Display ${index}`,
          index,
          primary: index === 1,
          host: listener.bind.kind === 'address' ? listener.bind.address : (lan ?? '127.0.0.1'),
          port: listener.port,
          auth,
        });
      }
      return screens;
    } catch (error) {
      logger.debug('[SCREENS] Linux detection failed', error);
      return [];
    }
  }
}
