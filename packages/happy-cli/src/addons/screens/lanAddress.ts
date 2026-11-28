/**
 * This machine's primary LAN IPv4: the address the happy-agent workspace
 * proxy uses to reach a VNC server here. Prefers 192.168.x, then the other
 * private ranges, then any external IPv4. Within a range a wired interface
 * wins over Wi-Fi, since a machine on both is usually reached by its cable.
 */

import { execFile } from 'child_process';
import { existsSync } from 'fs';
import os from 'os';

function rank(address: string): number {
  if (address.startsWith('192.168.')) return 0;
  if (address.startsWith('10.')) return 1;
  const m = /^172\.(\d+)\./.exec(address);
  if (m && Number(m[1]) >= 16 && Number(m[1]) <= 31) return 2;
  // Link-local is a last resort; it is rarely what a proxy can reach.
  if (address.startsWith('169.254.')) return 4;
  return 3;
}

// macOS: devices whose hardware port is Wi-Fi, read once in the background
// from `networksetup`. Until it answers (or if it fails) no device counts as
// Wi-Fi, which is the plain address order.
let macWifiDevices: Set<string> | null = null;
if (process.platform === 'darwin') {
  try {
    execFile('networksetup', ['-listallhardwareports'], { timeout: 5000 }, (error, stdout) => {
      if (error) return;
      const devices = new Set<string>();
      let port = '';
      for (const line of String(stdout).split('\n')) {
        const p = /^Hardware Port:\s*(.+)$/.exec(line.trim());
        if (p) { port = p[1]; continue; }
        const d = /^Device:\s*(\S+)$/.exec(line.trim());
        if (d && /wi-?fi|airport/i.test(port)) devices.add(d[1]);
      }
      macWifiDevices = devices;
    });
  } catch { /* no networksetup: keep the address order */ }
}

function isWireless(name: string): boolean {
  if (process.platform === 'linux') {
    return name.startsWith('wl')
      || existsSync(`/sys/class/net/${name}/wireless`)
      || existsSync(`/sys/class/net/${name}/phy80211`);
  }
  if (process.platform === 'darwin') return macWifiDevices?.has(name) ?? false;
  return false;
}

export function primaryLanIPv4(
  interfaces: NodeJS.Dict<os.NetworkInterfaceInfo[]> = os.networkInterfaces(),
  wireless: (name: string) => boolean = isWireless,
): string | null {
  const candidates: { address: string; rank: number; wireless: number; order: number }[] = [];
  let order = 0;
  for (const [name, infos] of Object.entries(interfaces)) {
    // Container and VM bridges are never the address a LAN peer uses.
    if (/^(docker|br-|veth|virbr|cni|flannel|podman|tailscale|utun|lo)/.test(name)) continue;
    let viaWifi: number | null = null;
    for (const info of infos ?? []) {
      const isV4 = info.family === 'IPv4' || (info.family as unknown) === 4;
      if (!isV4 || info.internal) continue;
      if (viaWifi === null) viaWifi = wireless(name) ? 1 : 0;
      candidates.push({ address: info.address, rank: rank(info.address), wireless: viaWifi, order: order++ });
    }
  }
  candidates.sort((a, b) => a.rank - b.rank || a.wireless - b.wireless || a.order - b.order);
  return candidates[0]?.address ?? null;
}
