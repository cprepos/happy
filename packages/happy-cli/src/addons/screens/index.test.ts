import { beforeEach, describe, expect, it, vi } from 'vitest';

const detect = vi.hoisted(() => ({ mac: vi.fn(), linux: vi.fn() }));
vi.mock('./macos', () => ({
  MacScreenSharingProvider: class { readonly id = 'macos-screen-sharing'; detect = detect.mac; },
}));
vi.mock('./linux', () => ({
  LinuxScreenProvider: class { readonly id = 'linux'; detect = detect.linux; },
}));
vi.mock('@/ui/logger', () => ({ logger: { debug: vi.fn() } }));

import { detectScreens, screenProvider } from './index';

const screen = { id: 'vnc-5900', name: 'Screen Sharing', index: 1, primary: true, host: '192.168.2.10', port: 5900, auth: 'vnc' as const };

describe('screenProvider', () => {
  it('picks the provider for macOS and Linux, and none elsewhere', () => {
    expect(screenProvider('darwin')?.id).toBe('macos-screen-sharing');
    expect(screenProvider('linux')?.id).toBe('linux');
    expect(screenProvider('win32')).toBeNull();
    expect(screenProvider('freebsd')).toBeNull();
  });
});

describe('detectScreens', () => {
  beforeEach(() => { detect.mac.mockReset(); detect.linux.mockReset(); });
  const current = () => (process.platform === 'darwin' ? detect.mac : detect.linux);

  it.runIf(process.platform === 'darwin' || process.platform === 'linux')('returns the provider\'s screens', async () => {
    current().mockResolvedValue([screen]);
    expect(await detectScreens()).toEqual([screen]);
  });

  it.runIf(process.platform === 'darwin' || process.platform === 'linux')('never throws: a provider failure reads as no screens', async () => {
    current().mockRejectedValue(new Error('boom'));
    expect(await detectScreens()).toEqual([]);
  });
});
