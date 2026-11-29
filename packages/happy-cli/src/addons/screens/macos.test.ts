import { beforeEach, describe, expect, it, vi } from 'vitest';

const probeRfb = vi.fn();
const failing = vi.hoisted(() => ({ error: null as Error | null }));
vi.mock('./rfbProbe', async (importOriginal) => ({
  ...(await importOriginal<typeof import('./rfbProbe')>()),
  probeRfb: async (...args: unknown[]) => {
    if (failing.error) throw failing.error;
    return probeRfb(...args);
  },
}));
vi.mock('./lanAddress', () => ({ primaryLanIPv4: () => '192.168.2.10' }));
vi.mock('@/ui/logger', () => ({ logger: { debug: () => {} } }));

/** A fresh module each time: the last conclusive auth is module state. */
async function provider() {
  vi.resetModules();
  const { MacScreenSharingProvider } = await import('./macos');
  return new MacScreenSharingProvider();
}

const rfb = (securityTypes: number[]) => ({ kind: 'rfb', version: '003.889', securityTypes });

describe('MacScreenSharingProvider', () => {
  beforeEach(() => { probeRfb.mockReset(); failing.error = null; });

  it('probes 127.0.0.1:5900 with a 2000 ms timeout', async () => {
    probeRfb.mockResolvedValue(rfb([2, 30]));
    await (await provider()).detect();
    expect(probeRfb).toHaveBeenCalledWith('127.0.0.1', 5900, 2000);
  });

  it('reports one screen with exactly the published shape', async () => {
    probeRfb.mockResolvedValue(rfb([30, 2]));
    const screens = await (await provider()).detect();
    expect(screens).toEqual([{
      id: 'vnc-5900', name: 'Screen Sharing', index: 1, primary: true,
      host: '192.168.2.10', port: 5900, auth: 'vnc',
    }]);
    expect(Object.keys(screens[0]).sort()).toEqual(['auth', 'host', 'id', 'index', 'name', 'port', 'primary']);
  });

  it('reads ard when the VNC password type is not offered', async () => {
    probeRfb.mockResolvedValue(rfb([30]));
    expect((await (await provider()).detect())[0].auth).toBe('ard');
  });

  it('reports nothing when port 5900 is closed', async () => {
    probeRfb.mockResolvedValue({ kind: 'closed' });
    expect(await (await provider()).detect()).toEqual([]);
  });

  it('defaults to vnc when the first probe is inconclusive', async () => {
    const p = await provider();
    probeRfb.mockResolvedValue({ kind: 'not-rfb' });
    expect((await p.detect())[0].auth).toBe('vnc');
  });

  it('keeps the last conclusive auth through timeouts and refusals', async () => {
    const p = await provider();
    probeRfb.mockResolvedValueOnce(rfb([30]));
    expect((await p.detect())[0].auth).toBe('ard');
    // A dropped greeting (the probe timing out after connecting) reads not-rfb.
    probeRfb.mockResolvedValueOnce({ kind: 'not-rfb' });
    expect((await p.detect())[0].auth).toBe('ard');
    probeRfb.mockResolvedValueOnce({ kind: 'refused', version: '003.889', reason: 'Too many attempts' });
    expect((await p.detect())[0].auth).toBe('ard');
    // A new conclusive answer replaces it.
    probeRfb.mockResolvedValueOnce(rfb([2]));
    expect((await p.detect())[0].auth).toBe('vnc');
    probeRfb.mockResolvedValueOnce({ kind: 'not-rfb' });
    expect((await p.detect())[0].auth).toBe('vnc');
  });

  it('never throws: a failing probe reads as no screens', async () => {
    const p = await provider();
    failing.error = new TypeError('probe failed');
    await expect(p.detect()).resolves.toEqual([]);
  });
});
