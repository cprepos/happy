/**
 * Keeps this machine's `screens` metadata current, and answers the
 * `screen-list` RPC. Started by the daemon (one `// addons` line in
 * src/daemon/run.ts); read by the machine client's keep-alive, whose
 * republish compare includes screens (src/api/apiMachine.ts).
 *
 * The watch re-detects every 60 s into a cache. The keep-alive (every 20 s)
 * compares that cache with the published metadata and republishes on change,
 * so there is one publisher and no metadata-version race.
 *
 * Screens carry endpoints and the auth kind only, never a password.
 */

import { logger } from '@/ui/logger';
import type { MachineMetadata } from '@/api/types';
import type { RpcHandlerManager } from '@/api/rpc/RpcHandlerManager';
import { detectScreens } from './index';
import type { Screen } from './types';

const REDETECT_MS = 60_000;
/** How long daemon startup waits for the first detection before registering. */
const FIRST_DETECTION_WAIT_MS = 1_500;

/** undefined until this process has detected once: never publish a guess. */
let latest: Screen[] | undefined;
let watch: NodeJS.Timeout | null = null;
let detecting: Promise<Screen[]> | null = null;

/** Order-independent and field-order-independent, so a re-detection that found the same screens is no change. */
function screensKey(screens: readonly Screen[] | undefined): string {
  return JSON.stringify((screens ?? [])
    .map((s) => [s.id, s.name, s.index, s.primary, s.host, s.port, s.auth, s.width ?? null, s.height ?? null])
    .sort((a, b) => String(a[0]).localeCompare(String(b[0]))));
}

function redetect(): Promise<Screen[]> {
  detecting ??= detectScreens()
    .then((screens) => {
      if (screensKey(screens) !== screensKey(latest)) {
        logger.debug(`[SCREENS] Detected ${screens.length} screen(s): ${screens.map((s) => `${s.id}@${s.host}:${s.port}/${s.auth}`).join(', ') || 'none'}`);
      }
      latest = screens;
      return screens;
    })
    .finally(() => { detecting = null; });
  return detecting;
}

/**
 * Starts the 60 s re-detection (once per process) and resolves with the first
 * detection, or undefined if it takes longer than 1.5 s; the keep-alive then
 * publishes it once it lands. Never rejects.
 */
export async function startScreenWatch(): Promise<Screen[] | undefined> {
  if (!watch) {
    watch = setInterval(() => { void redetect(); }, REDETECT_MS);
    watch.unref?.();
  }
  let timer: NodeJS.Timeout | undefined;
  const timeout = new Promise<undefined>((resolve) => {
    timer = setTimeout(() => resolve(undefined), FIRST_DETECTION_WAIT_MS);
    timer.unref?.();
  });
  try {
    return await Promise.race([redetect(), timeout]);
  } finally {
    clearTimeout(timer);
  }
}

/** True when the detected screens differ from what the machine metadata publishes. */
export function screensChanged(metadata: MachineMetadata | null | undefined): boolean {
  return latest !== undefined && screensKey(metadata?.screens) !== screensKey(latest);
}

/** The screens to publish: the latest detection, else whatever is already published. */
export function publishedScreens(metadata: MachineMetadata | null | undefined): Screen[] | undefined {
  return latest ?? metadata?.screens;
}

/** `screen-list`: a fresh detection, which also refreshes the published cache. */
export function registerScreenHandlers(rpcHandlerManager: RpcHandlerManager): void {
  rpcHandlerManager.registerHandler<unknown, Screen[]>('screen-list', () => redetect());
}
