import { beforeEach, describe, expect, it, vi } from 'vitest';

/** A fake /proc: file contents, directory listings and fd links. */
const proc = vi.hoisted(() => ({
  files: new Map<string, string>(),
  dirs: new Map<string, string[]>(),
  links: new Map<string, string>(),
}));

vi.mock('fs', async (importOriginal) => {
  const actual = await importOriginal<typeof import('fs')>();
  const missing = (path: string) => Object.assign(new Error(`ENOENT: ${path}`), { code: 'ENOENT' });
  const readFileSync = (path: string) => { const v = proc.files.get(String(path)); if (v === undefined) throw missing(String(path)); return v; };
  const readdirSync = (path: string) => { const v = proc.dirs.get(String(path)); if (!v) throw missing(String(path)); return v; };
  const readlinkSync = (path: string) => { const v = proc.links.get(String(path)); if (!v) throw missing(String(path)); return v; };
  const fake = { ...actual, readFileSync, readdirSync, readlinkSync };
  return { ...fake, default: fake };
});

const probeRfb = vi.fn();
vi.mock('./rfbProbe', async (importOriginal) => ({
  ...(await importOriginal<typeof import('./rfbProbe')>()),
  probeRfb: (...args: unknown[]) => probeRfb(...args),
}));
const lan = vi.hoisted(() => ({ address: '192.168.2.87' as string | null }));
vi.mock('./lanAddress', () => ({ primaryLanIPv4: () => lan.address }));
vi.mock('@/ui/logger', () => ({ logger: { debug: vi.fn() } }));

import { LinuxScreenProvider, vncListeners } from './linux';

const HEADER = '  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode';
const ANY4 = '00000000';
const LOOP4 = '0100007F';
const ANY6 = '00000000000000000000000000000000';
const LOOP6 = '00000000000000000000000001000000';
/** 192.168.2.87, little-endian. */
const LAN4 = '5702A8C0';

function row(address: string, port: number, inode: string, state = '0A'): string {
  const portHex = port.toString(16).toUpperCase().padStart(4, '0');
  return `   0: ${address}:${portHex} 00000000:0000 ${state} 00000000:00000000 00:00000000 00000000  1000        0 ${inode} 1 0000000000000000 100 0 0 10 0`;
}
const table = (...rows: string[]) => [HEADER, ...rows].join('\n') + '\n';

/** One VNC server process holding socket inodes. */
function server(pid: string, comm: string, inodes: string[]) {
  proc.files.set(`/proc/${pid}/comm`, `${comm}\n`);
  proc.dirs.set(`/proc/${pid}/fd`, inodes.map((_, i) => String(i + 3)));
  inodes.forEach((inode, i) => proc.links.set(`/proc/${pid}/fd/${i + 3}`, `socket:[${inode}]`));
}

function setProc(tcp: string, tcp6: string, pids: string[]) {
  proc.files.set('/proc/net/tcp', tcp);
  proc.files.set('/proc/net/tcp6', tcp6);
  proc.dirs.set('/proc', [...pids, 'self', 'net', 'sys']);
}

const rfb = (securityTypes: number[]) => ({ kind: 'rfb', version: '003.008', securityTypes });

describe('vncListeners', () => {
  it('keeps listening sockets on 5900-5910 only, merged across IPv4 and IPv6', () => {
    const listeners = vncListeners([
      table(row(ANY4, 22, '1'), row(LOOP4, 5900, '10'), row(ANY4, 5911, '2'), row(ANY4, 5899, '3'), row(ANY4, 5905, '4', '01')),
      table(row(ANY6, 5900, '11'), row(LOOP6, 5910, '12')),
    ]);
    expect(listeners.map((l) => ({ port: l.port, bind: l.bind, inodes: [...l.inodes] }))).toEqual([
      // Loopback IPv4 plus any IPv6: the widest bind wins.
      { port: 5900, bind: { kind: 'any' }, inodes: ['10', '11'] },
      { port: 5910, bind: { kind: 'loopback' }, inodes: ['12'] },
    ]);
  });

  it('reads specific IPv4 binds, including v4-mapped IPv6', () => {
    const listeners = vncListeners([table(row(LAN4, 5901, '1')), table(row(`0000000000000000FFFF0000${LAN4}`, 5902, '2'))]);
    expect(listeners.map((l) => l.bind)).toEqual([
      { kind: 'address', address: '192.168.2.87' },
      { kind: 'address', address: '192.168.2.87' },
    ]);
  });

  it('reads empty or missing tables as no listeners', () => {
    expect(vncListeners(['', ''])).toEqual([]);
    expect(vncListeners([HEADER])).toEqual([]);
  });
});

describe('LinuxScreenProvider', () => {
  beforeEach(() => {
    proc.files.clear();
    proc.dirs.clear();
    proc.links.clear();
    probeRfb.mockReset();
    lan.address = '192.168.2.87';
  });

  it('finds nothing when no VNC server listens', async () => {
    setProc(table(row(ANY4, 22, '1')), table(), []);
    expect(await new LinuxScreenProvider().detect()).toEqual([]);
    expect(probeRfb).not.toHaveBeenCalled();
  });

  it('finds nothing when /proc cannot be read', async () => {
    expect(await new LinuxScreenProvider().detect()).toEqual([]);
  });

  it('detects RealVNC Server, gnome-remote-desktop and x11vnc, one screen per port', async () => {
    setProc(
      table(row(ANY4, 5900, '100'), row(LAN4, 5902, '300')),
      table(row(ANY6, 5901, '200')),
      ['41', '42', '43', '44'],
    );
    // comm is cut at 15 characters by the kernel.
    server('41', 'vncserver-x11-c', ['100']);
    server('42', 'gnome-remote-de', ['200']);
    server('43', 'x11vnc', ['300']);
    server('44', 'bash', []);
    probeRfb.mockImplementation(async (_host: string, port: number) => rfb(port === 5901 ? [1] : [2]));

    const screens = await new LinuxScreenProvider().detect();
    expect(screens).toEqual([
      { id: 'vnc-5900', name: 'Display 1 (RealVNC)', index: 1, primary: true, host: '192.168.2.87', port: 5900, auth: 'vnc' },
      { id: 'vnc-5901', name: 'Display 2 (GNOME Remote Desktop)', index: 2, primary: false, host: '192.168.2.87', port: 5901, auth: 'none' },
      { id: 'vnc-5902', name: 'Display 3 (x11vnc)', index: 3, primary: false, host: '192.168.2.87', port: 5902, auth: 'vnc' },
    ]);
    // A server bound to one address is probed there; the rest on loopback.
    expect(probeRfb.mock.calls.map((c) => [c[0], c[1]]).sort()).toEqual([
      ['127.0.0.1', 5900], ['127.0.0.1', 5901], ['192.168.2.87', 5902],
    ]);
  });

  it('labels each server by name', async () => {
    for (const [comm, label] of [['vncserver', 'RealVNC'], ['vncagent', 'RealVNC'], ['Xvnc', 'TigerVNC'], ['x0vncserver', 'TigerVNC']]) {
      proc.links.clear();
      setProc(table(row(ANY4, 5900, '7')), '', ['9']);
      server('9', comm, ['7']);
      probeRfb.mockResolvedValue(rfb([2]));
      expect((await new LinuxScreenProvider().detect())[0].name).toBe(`Display 1 (${label})`);
    }
  });

  it('leaves a screen unlabelled when its owner is unreadable, and never guesses', async () => {
    setProc(table(row(ANY4, 5900, '100')), '', ['41']);
    // x11vnc runs (e.g. in a container) but its fds are not ours to read.
    proc.files.set('/proc/41/comm', 'x11vnc\n');
    probeRfb.mockResolvedValue(rfb([2]));
    expect((await new LinuxScreenProvider().detect())[0].name).toBe('Display 1');
  });

  it('skips loopback-only servers without probing them', async () => {
    setProc(table(row(LOOP4, 5900, '1'), row(ANY4, 5901, '2')), table(row(LOOP6, 5902, '3')), []);
    probeRfb.mockResolvedValue(rfb([2]));
    const screens = await new LinuxScreenProvider().detect();
    expect(screens.map((s) => s.id)).toEqual(['vnc-5901']);
    expect(probeRfb).toHaveBeenCalledTimes(1);
  });

  it('skips ports that are not RFB or offer nothing the viewer speaks, and renumbers', async () => {
    setProc(table(row(ANY4, 5900, '1'), row(ANY4, 5901, '2'), row(ANY4, 5902, '3'), row(ANY4, 5903, '4')), '', []);
    probeRfb.mockImplementation(async (_h: string, port: number) => ({
      5900: { kind: 'not-rfb' },
      // RealVNC Server's default RealVNC-only authentication.
      5901: rfb([13, 5]),
      5902: { kind: 'refused', version: '003.008', reason: 'Too many security failures' },
      5903: rfb([30]),
    })[port]);
    expect(await new LinuxScreenProvider().detect()).toEqual([
      { id: 'vnc-5903', name: 'Display 1', index: 1, primary: true, host: '192.168.2.87', port: 5903, auth: 'ard' },
    ]);
  });

  it('falls back to 127.0.0.1 with no LAN address', async () => {
    lan.address = null;
    setProc(table(row(ANY4, 5900, '1')), '', []);
    probeRfb.mockResolvedValue(rfb([2]));
    expect((await new LinuxScreenProvider().detect())[0].host).toBe('127.0.0.1');
  });

  it('never throws: a failing probe reads as no screens', async () => {
    setProc(table(row(ANY4, 5900, '1')), '', []);
    probeRfb.mockRejectedValue(new Error('boom'));
    expect(await new LinuxScreenProvider().detect()).toEqual([]);
  });
});
