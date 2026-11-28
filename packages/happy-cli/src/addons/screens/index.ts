/**
 * This machine's viewable displays, from the provider for its OS. Only
 * macOS and Linux are supported; anything else has none.
 */

import { logger } from '@/ui/logger';
import { LinuxScreenProvider } from './linux';
import { MacScreenSharingProvider } from './macos';
import type { Screen, ScreenProvider } from './types';

export type { Screen, ScreenAuth, ScreenProvider } from './types';
export { ScreenSchema, ScreenAuthSchema } from './types';

export function screenProvider(platform: NodeJS.Platform = process.platform): ScreenProvider | null {
  switch (platform) {
    case 'darwin': return new MacScreenSharingProvider();
    case 'linux': return new LinuxScreenProvider();
    default: return null;
  }
}

/** Never throws: a provider failure is logged and reads as no screens. */
export async function detectScreens(): Promise<Screen[]> {
  const provider = screenProvider();
  if (!provider) return [];
  try {
    return await provider.detect();
  } catch (error) {
    logger.debug(`[SCREENS] ${provider.id} detection failed`, error);
    return [];
  }
}
