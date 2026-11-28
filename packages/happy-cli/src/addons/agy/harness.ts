/**
 * agy's entry in the addons harness registry
 * (src/addons/harnesses/registry.ts). Upstream already runs and detects agy;
 * ours adds `--resume` and its help line.
 */

import type { HarnessAddon } from '@/addons/harnesses/types';

export const agyHarness: HarnessAddon = {
  name: 'agy',
  usage: ['  happy agy --resume <id> Continue an agy conversation'],
};
