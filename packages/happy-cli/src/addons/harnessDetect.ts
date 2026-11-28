/**
 * Detection of the harnesses we add, kept out of upstream's detectCLI.ts so
 * upstream merges do not conflict there. detectCLI spreads it into its
 * answer in one line:
 *
 *   return { claude, codex, gemini, openclaw, agy, ...harnessAvailability(), ... }; // addons
 *
 * OpenCode counts as available when its resolver finds the binary, including
 * the installer's location off PATH (~/.opencode/bin).
 */

import { findOpencodeBin } from '@/addons/opencode/constants';

export function harnessAvailability(): { opencode: boolean } {
  return { opencode: findOpencodeBin() !== undefined };
}
