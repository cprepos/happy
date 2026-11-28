/**
 * macOS Screen Sharing (System Settings > Sharing > Screen Sharing, with
 * "VNC viewers may control screen with password"), on port 5900.
 *
 * macOS serves every display in one framebuffer, so this reports one Screen
 * for the whole desktop; switching displays on the Mac is a viewport preset
 * over that framebuffer in the viewer. Read-only: one RFB greeting on
 * 127.0.0.1:5900, hung up before authentication.
 */

import { logger } from '@/ui/logger';
import { primaryLanIPv4 } from './lanAddress';
import { probeRfb, RFB_SECURITY_VNC } from './rfbProbe';
import type { Screen, ScreenProvider } from './types';

const SCREEN_SHARING_PORT = 5900;

export class MacScreenSharingProvider implements ScreenProvider {
  readonly id = 'macos-screen-sharing';

  async detect(): Promise<Screen[]> {
    try {
      const probe = await probeRfb('127.0.0.1', SCREEN_SHARING_PORT);
      if (probe.kind === 'closed') return [];
      // Listening but no type list (a refusal such as "too many attempts", or
      // a garbled greeting): it is still Screen Sharing; the account login
      // (ARD) is what it always accepts.
      const auth = probe.kind === 'rfb' && probe.securityTypes.includes(RFB_SECURITY_VNC) ? 'vnc' : 'ard';
      if (probe.kind !== 'rfb') logger.debug(`[SCREENS] Screen Sharing on ${SCREEN_SHARING_PORT} answered ${probe.kind}`);
      return [{
        id: `vnc-${SCREEN_SHARING_PORT}`,
        name: 'Screen Sharing',
        index: 1,
        primary: true,
        host: primaryLanIPv4() ?? '127.0.0.1',
        port: SCREEN_SHARING_PORT,
        auth,
      }];
    } catch (error) {
      logger.debug('[SCREENS] macOS detection failed', error);
      return [];
    }
  }
}
