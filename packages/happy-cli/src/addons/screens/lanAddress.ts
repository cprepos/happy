/**
 * This machine's primary LAN IPv4: the address the happy-agent workspace
 * proxy uses to reach a VNC server here. Prefers 192.168.x, then the other
 * private ranges, then any external IPv4.
 */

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

export function primaryLanIPv4(
  interfaces: NodeJS.Dict<os.NetworkInterfaceInfo[]> = os.networkInterfaces(),
): string | null {
  const candidates: { address: string; rank: number; order: number }[] = [];
  let order = 0;
  for (const [name, infos] of Object.entries(interfaces)) {
    // Container and VM bridges are never the address a LAN peer uses.
    if (/^(docker|br-|veth|virbr|cni|flannel|podman|tailscale|utun|lo)/.test(name)) continue;
    for (const info of infos ?? []) {
      const isV4 = info.family === 'IPv4' || (info.family as unknown) === 4;
      if (!isV4 || info.internal) continue;
      candidates.push({ address: info.address, rank: rank(info.address), order: order++ });
    }
  }
  candidates.sort((a, b) => a.rank - b.rank || a.order - b.order);
  return candidates[0]?.address ?? null;
}
