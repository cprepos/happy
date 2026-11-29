import type os from 'os';
import { describe, expect, it, vi } from 'vitest';
import { primaryLanIPv4 } from './lanAddress';

type Interfaces = NodeJS.Dict<os.NetworkInterfaceInfo[]>;

const v4 = (address: string, internal = false): os.NetworkInterfaceInfo => ({
  address, netmask: '255.255.255.0', family: 'IPv4', mac: '00:00:00:00:00:00', internal, cidr: `${address}/24`,
});
const v6 = (address: string): os.NetworkInterfaceInfo => ({
  address, netmask: 'ffff:ffff:ffff:ffff::', family: 'IPv6', mac: '00:00:00:00:00:00', internal: false, cidr: `${address}/64`, scopeid: 0,
});

const wifi = (names: string[]) => (name: string) => names.includes(name);

describe('primaryLanIPv4', () => {
  it('prefers a wired interface over Wi-Fi in the same range, whatever the order', () => {
    const interfaces: Interfaces = { wlan0: [v4('192.168.2.50')], eth0: [v4('192.168.2.87')] };
    expect(primaryLanIPv4(interfaces, wifi(['wlan0']))).toBe('192.168.2.87');
    const mac: Interfaces = { en0: [v4('192.168.2.20')], en7: [v4('192.168.2.21')] };
    expect(primaryLanIPv4(mac, wifi(['en0']))).toBe('192.168.2.21');
  });

  it('keeps interface order when nothing is wireless', () => {
    expect(primaryLanIPv4({ en0: [v4('192.168.2.20')], en7: [v4('192.168.2.21')] }, () => false)).toBe('192.168.2.20');
  });

  it('ranks the address range above wired-ness', () => {
    expect(primaryLanIPv4({ eth0: [v4('10.0.0.5')], wlan0: [v4('192.168.1.5')] }, wifi(['wlan0']))).toBe('192.168.1.5');
  });

  it('orders 192.168, then 10, then 172.16-31, then other, then link-local', () => {
    const interfaces: Interfaces = {
      a: [v4('169.254.1.2')], b: [v4('8.8.4.4')], c: [v4('172.20.0.2')], d: [v4('10.1.1.1')], e: [v4('192.168.0.9')],
    };
    expect(primaryLanIPv4(interfaces, () => false)).toBe('192.168.0.9');
    delete interfaces.e;
    expect(primaryLanIPv4(interfaces, () => false)).toBe('10.1.1.1');
    delete interfaces.d;
    expect(primaryLanIPv4(interfaces, () => false)).toBe('172.20.0.2');
    delete interfaces.c;
    expect(primaryLanIPv4(interfaces, () => false)).toBe('8.8.4.4');
    delete interfaces.b;
    // Link-local only as a last resort.
    expect(primaryLanIPv4(interfaces, () => false)).toBe('169.254.1.2');
    // 172.32 is not private: an "other" address.
    expect(primaryLanIPv4({ a: [v4('169.254.1.2')], b: [v4('172.32.0.1')] }, () => false)).toBe('172.32.0.1');
  });

  it('ignores loopback, internal addresses, IPv6, and container or VPN bridges', () => {
    const interfaces: Interfaces = {
      lo: [v4('127.0.0.1', true)],
      lo0: [v4('192.168.99.1')],
      docker0: [v4('192.168.50.1')],
      'br-1234': [v4('192.168.60.1')],
      veth0: [v4('192.168.70.1')],
      virbr0: [v4('192.168.122.1')],
      tailscale0: [v4('192.168.80.1')],
      utun3: [v4('192.168.90.1')],
      eth1: [v4('192.168.1.1', true), v6('fe80::1')],
      eth0: [v6('fe80::2'), v4('10.0.0.7')],
    };
    expect(primaryLanIPv4(interfaces, () => false)).toBe('10.0.0.7');
  });

  it('accepts the numeric family some Node versions report', () => {
    const info = { ...v4('192.168.3.3'), family: 4 as unknown as 'IPv4' };
    expect(primaryLanIPv4({ eth0: [info] }, () => false)).toBe('192.168.3.3');
  });

  it('returns null with no usable address', () => {
    expect(primaryLanIPv4({ lo: [v4('127.0.0.1', true)], eth0: [v6('fe80::1')], none: undefined }, () => false)).toBeNull();
    expect(primaryLanIPv4({}, () => false)).toBeNull();
  });

  it('asks the wireless check once per interface, and only for ones with a usable address', () => {
    const wireless = vi.fn(() => false);
    primaryLanIPv4({ eth0: [v4('192.168.1.2'), v4('192.168.1.3')], eth1: [v6('fe80::1')], docker0: [v4('172.17.0.1')] }, wireless);
    expect(wireless.mock.calls).toEqual([['eth0']]);
  });

  it('reads os.networkInterfaces by default', async () => {
    vi.resetModules();
    vi.doMock('os', async (importOriginal) => {
      const actual = await importOriginal<typeof import('os')>();
      const networkInterfaces = () => ({ lo: [v4('127.0.0.1', true)], eth9: [v4('192.168.44.4')] });
      return { ...actual, default: { ...actual, networkInterfaces }, networkInterfaces };
    });
    const { primaryLanIPv4: fresh } = await import('./lanAddress');
    expect(fresh(undefined, () => false)).toBe('192.168.44.4');
    vi.doUnmock('os');
  });
});
