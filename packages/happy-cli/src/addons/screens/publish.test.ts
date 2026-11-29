import { beforeEach, describe, expect, it, vi } from 'vitest';
import type { MachineMetadata } from '@/api/types';
import type { Screen } from './types';

const detectScreens = vi.fn<() => Promise<Screen[]>>();
vi.mock('./index', () => ({ detectScreens: () => detectScreens() }));
vi.mock('@/ui/logger', () => ({ logger: { debug: vi.fn() } }));

const a: Screen = { id: 'vnc-5900', name: 'Display 1', index: 1, primary: true, host: '192.168.2.87', port: 5900, auth: 'vnc' };
const b: Screen = { id: 'vnc-5901', name: 'Display 2', index: 2, primary: false, host: '192.168.2.87', port: 5901, auth: 'none' };
const meta = (screens?: Screen[]) => ({ host: 'prep-max', screens } as unknown as MachineMetadata);

/** A fresh module each time: the detection cache is module state. */
async function fresh() {
  vi.resetModules();
  return import('./publish');
}

describe('screens metadata publish', () => {
  beforeEach(() => detectScreens.mockReset());

  it('never reports a change, or publishes a guess, before the first detection', async () => {
    const publish = await fresh();
    expect(publish.screensChanged(meta([a]))).toBe(false);
    expect(publish.screensChanged(null)).toBe(false);
    expect(publish.publishedScreens(meta([a]))).toEqual([a]);
    expect(publish.publishedScreens(null)).toBeUndefined();
  });

  it('compares screens: a change in any published field is a change', async () => {
    const publish = await fresh();
    detectScreens.mockResolvedValue([a, b]);
    expect(await publish.startScreenWatch()).toEqual([a, b]);

    expect(publish.screensChanged(meta([a, b]))).toBe(false);
    // Order- and field-order-independent.
    expect(publish.screensChanged(meta([{ ...b }, { auth: a.auth, port: a.port, host: a.host, primary: a.primary, index: a.index, name: a.name, id: a.id }]))).toBe(false);

    expect(publish.screensChanged(meta(undefined))).toBe(true);
    expect(publish.screensChanged(null)).toBe(true);
    expect(publish.screensChanged(meta([a]))).toBe(true);
    for (const change of [{ name: 'x' }, { index: 9 }, { primary: false }, { host: '10.0.0.1' }, { port: 5909 }, { auth: 'ard' as const }, { width: 1920 }, { height: 1080 }]) {
      expect(publish.screensChanged(meta([{ ...a, ...change }, b]))).toBe(true);
    }
    expect(publish.publishedScreens(meta([]))).toEqual([a, b]);
  });

  it('an empty detection against unpublished screens is no change', async () => {
    const publish = await fresh();
    detectScreens.mockResolvedValue([]);
    await publish.startScreenWatch();
    expect(publish.screensChanged(meta(undefined))).toBe(false);
    expect(publish.screensChanged(meta([]))).toBe(false);
    expect(publish.screensChanged(meta([a]))).toBe(true);
  });

  it('startScreenWatch resolves undefined after 1.5 s and the cache fills when detection lands', async () => {
    vi.useFakeTimers();
    try {
      const publish = await fresh();
      let land!: (screens: Screen[]) => void;
      detectScreens.mockReturnValue(new Promise((resolve) => { land = resolve; }));
      const started = publish.startScreenWatch();
      await vi.advanceTimersByTimeAsync(1_500);
      expect(await started).toBeUndefined();
      expect(publish.screensChanged(meta([]))).toBe(false);
      land([a]);
      await vi.advanceTimersByTimeAsync(0);
      expect(publish.screensChanged(meta([]))).toBe(true);
      expect(publish.publishedScreens(meta([]))).toEqual([a]);
    } finally {
      vi.useRealTimers();
    }
  });

  it('re-detects every 60 s', async () => {
    vi.useFakeTimers();
    try {
      const publish = await fresh();
      detectScreens.mockResolvedValue([a]);
      await publish.startScreenWatch();
      expect(detectScreens).toHaveBeenCalledTimes(1);
      detectScreens.mockResolvedValue([a, b]);
      await vi.advanceTimersByTimeAsync(60_000);
      expect(detectScreens).toHaveBeenCalledTimes(2);
      expect(publish.publishedScreens(null)).toEqual([a, b]);
    } finally {
      vi.useRealTimers();
    }
  });

  it('screen-list answers a fresh detection', async () => {
    const publish = await fresh();
    const handlers = new Map<string, () => Promise<unknown>>();
    publish.registerScreenHandlers({ registerHandler: (name: string, fn: () => Promise<unknown>) => handlers.set(name, fn) } as never);
    detectScreens.mockResolvedValue([b]);
    expect(await handlers.get('screen-list')!()).toEqual([b]);
    expect(publish.publishedScreens(null)).toEqual([b]);
  });
});
