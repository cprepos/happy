import { beforeEach, describe, expect, it, vi } from 'vitest';

import { findOpencodeBin, resolveOpencodeBin } from '@/addons/opencode/constants';
import { harnessAvailability, harnessCommands, harnessUsage, resolveKnownAcpCommand } from './registry';

vi.mock('@/addons/opencode/constants', () => ({ findOpencodeBin: vi.fn(), resolveOpencodeBin: vi.fn() }));

const mockedFindOpencodeBin = vi.mocked(findOpencodeBin);
const mockedResolveOpencodeBin = vi.mocked(resolveOpencodeBin);

describe('harnessAvailability', () => {
  beforeEach(() => {
    mockedFindOpencodeBin.mockReset();
    mockedFindOpencodeBin.mockReturnValue(undefined);
  });

  it('reports OpenCode when its resolver finds the installer location off PATH', () => {
    expect(harnessAvailability().opencode).toBe(false);

    mockedFindOpencodeBin.mockReturnValue('/home/person/.opencode/bin/opencode');

    expect(harnessAvailability().opencode).toBe(true);
  });
});

describe('harness registry', () => {
  it('lists the agy and OpenCode usage lines, agy first', () => {
    expect(harnessUsage.split('\n')[0]).toContain('happy agy --resume <id>');
    expect(harnessUsage).toContain('happy opencode --acp');
  });

  it('registers the opencode and desktop app subcommands', () => {
    expect(harnessCommands.map(([name]) => name)).toEqual(['opencode', 'attach', 'desktop']);
  });

  it('resolves only our known ACP agents', () => {
    mockedResolveOpencodeBin.mockReturnValue('/home/person/.opencode/bin/opencode');
    expect(resolveKnownAcpCommand('opencode', 'opencode')).toBe('/home/person/.opencode/bin/opencode');
    expect(resolveKnownAcpCommand('gemini', 'gemini')).toBe('gemini');
  });
});
