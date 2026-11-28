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
import type { Screen, ScreenAuth, ScreenProvider } from './types';

const SCREEN_SHARING_PORT = 5900;
/** Screen Sharing can be slow to send its greeting, especially under throttling. */
const PROBE_TIMEOUT_MS = 2000;

/**
 * The last auth a probe answered with a full security-type list. Screen
 * Sharing throttles clients that hang up before authenticating, so some
 * probes get dropped or refused; those keep this instead of guessing.
 */
let lastAuth: ScreenAuth | undefined;

function screen(auth: ScreenAuth): Screen {
  return {
    id: `vnc-${SCREEN_SHARING_PORT}`,
    name: 'Screen Sharing',
    index: 1,
    primary: true,
    host: primaryLanIPv4() ?? '127.0.0.1',
    port: SCREEN_SHARING_PORT,
    auth,
  };
}

export class MacScreenSharingProvider implements ScreenProvider {
  readonly id = 'macos-screen-sharing';

  async detect(): Promise<Screen[]> {
    try {
      const probe = await probeRfb('127.0.0.1', SCREEN_SHARING_PORT, PROBE_TIMEOUT_MS);
      if (probe.kind === 'closed') return [];
      let auth: ScreenAuth;
      if (probe.kind === 'rfb') {
        auth = probe.securityTypes.includes(RFB_SECURITY_VNC) ? 'vnc' : 'ard';
        lastAuth = auth;
      } else {
        // Listening but no type list (a throttled or dropped greeting, or a
        // refusal such as "too many attempts"): it is still Screen Sharing.
        // Keep the last conclusive answer; with none yet, assume the VNC
        // password is on (the setup this addon expects). The viewer
        // negotiates whatever the server actually offers.
        auth = lastAuth ?? 'vnc';
        logger.debug(`[SCREENS] Screen Sharing on ${SCREEN_SHARING_PORT} answered ${probe.kind}; keeping auth ${auth}`);
      }
      return [screen(auth)];
    } catch (error) {
      logger.debug('[SCREENS] macOS detection failed', error);
      return [];
    }
  }
}
