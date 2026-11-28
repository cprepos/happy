import { beforeEach, describe, expect, it, vi } from 'vitest';

import { findOpencodeBin } from '@/addons/opencode/constants';
import { harnessAvailability } from './harnessDetect';

vi.mock('@/addons/opencode/constants', () => ({ findOpencodeBin: vi.fn() }));

const mockedFindOpencodeBin = vi.mocked(findOpencodeBin);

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
