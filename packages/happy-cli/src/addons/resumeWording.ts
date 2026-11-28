/**
 * Our wording for two daemon resume failures the app shows to the user.
 * Upstream reports them as "Session webhook timeout for PID N" and as a raw
 * ENOENT thrown by fs.access when the session's folder is gone.
 *
 * Hooks in daemon/run.ts, each one line marked `// addons`:
 *   errorMessage: webhookTimeoutMessage(happyProcess.pid),
 *   const missing = await resumeFolderMissing(launch.cwd); if (missing) return missing;
 */

import fs from 'fs/promises';
import type { SpawnSessionResult } from '@/modules/common/registerCommonHandlers';

/** The spawned agent did not call the session webhook in time. */
export function webhookTimeoutMessage(pid: number | undefined): string {
  return `The agent did not report in within 15 seconds (PID ${pid}). It may still come online; if it does not, try again.`;
}

/**
 * An error result when the session's folder no longer exists (temporary
 * folders in particular do not survive a reboot), or null when it does.
 */
export async function resumeFolderMissing(cwd: string): Promise<SpawnSessionResult | null> {
  try {
    await fs.access(cwd);
    return null;
  } catch {
    return { type: 'error', errorMessage: `The folder ${cwd} is no longer on this computer, so this session cannot be resumed there.` };
  }
}
