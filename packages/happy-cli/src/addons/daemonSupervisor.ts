/**
 * Our launchd / systemd supervision of the daemon, kept out of upstream files
 * so upstream merges do not conflict there. Upstream has none: its daemon
 * replaces itself in-process (run.ts says it "should probably migrate" to
 * launchd/systemd), and its daemon/mac/install.ts LaunchDaemon is unused.
 * The parsing and the restart command live in addons/supervisor.ts.
 *
 * Why: a daemon kept up by a service manager that replaces itself, or that
 * another CLI process replaces, leaves an unsupervised daemon beside the
 * service. The service manager restarts its own, and the two keep replacing
 * each other.
 *
 * How it works:
 * - selfhost/cli-service/install-service.sh sets HAPPY_DAEMON_SUPERVISOR in the
 *   service definition: `launchd:com.happy.cli-daemon` (plist
 *   EnvironmentVariables) or `systemd:happy-cli-daemon.service` (unit). On
 *   macOS a job installed before that still has
 *   XPC_SERVICE_NAME=com.happy.cli-daemon, which counts as the same. Neither
 *   reaches session children (addons/supervisor.ts, withoutDaemonScopedEnv).
 * - The daemon writes it to its state file (daemon.control.json) as
 *   `supervisor` (the DaemonLocallyPersistedState augmentation below).
 * - When the bundle is replaced on disk, a supervised daemon releases its
 *   ownership and exits 75 (exitForSupervisor) so the service manager starts
 *   the new bundle; bin/happy.mjs passes the exit code through. Sessions keep
 *   running and the new daemon adopts them from their owner locks.
 * - Other CLI processes that find the running daemon's version differs
 *   (ensureDaemonRunning, and startDaemon itself) restart a supervised daemon
 *   through `launchctl kickstart -k gui/$UID/<label>` or
 *   `systemctl --user restart <unit>` when they are not that service, and
 *   wait for a current daemon. If that fails they warn and fall back to
 *   upstream's path: start a daemon, which stops the old one and takes over.
 *
 * Hooks, each one line marked `// addons`:
 *   daemon/ensureDaemonRunning.ts  const stateBefore = await readDaemonState();
 *                                  if (await restartDaemonThroughSupervisor(stateBefore?.supervisor)) return;
 *   daemon/sessionEnvironment.ts   ...withoutDaemonScopedEnv(sanitizeSessionEnvironment(ambientEnv)),
 *   daemon/run.ts                  const supervisor = detectDaemonSupervisor();
 *                                  await restartRunningDaemonThroughItsSupervisor(supervisor);
 *                                  ...(supervisor ? { supervisor } : {}),   (daemon state)
 *                                  exitForSupervisor(supervisor);           (bundle handoff)
 */

import { logger } from '@/ui/logger';
import { readDaemonState } from '@/persistence';
import { isDaemonRunningCurrentlyInstalledHappyVersion } from '@/daemon/controlClient';
import {
  decideHandoff,
  detectDaemonSupervisor,
  restartSupervisedDaemon,
  type RestartSupervisedDaemonDeps,
} from '@/addons/supervisor';

declare module '../persistence' {
  interface DaemonLocallyPersistedState {
    /** `launchd:<label>` or `systemd:<unit>` when a service manager keeps this daemon running. */
    supervisor?: string;
  }
}

const SUPERVISED_READY_TIMEOUT_MS = 20_000;
const SUPERVISED_READY_POLL_INTERVAL_MS = 100;

/**
 * When the running daemon is kept up by launchd or systemd and this process
 * is not that service, restart it through the service manager.
 *
 * Returns true once a daemon of this CLI version is ready. Returns false when
 * there is no supervisor to ask, or asking failed, so the caller falls back
 * to starting one itself.
 */
export async function restartDaemonThroughSupervisor(
  supervisor: string | undefined,
  deps?: RestartSupervisedDaemonDeps,
): Promise<boolean> {
  if (!supervisor || supervisor === detectDaemonSupervisor()) return false;

  try {
    logger.debug(`Restarting the Happy background service through its supervisor (${supervisor})`);
    restartSupervisedDaemon(supervisor, deps);
  } catch (error) {
    logger.warn(`[DAEMON] SUPERVISOR RESTART FAILED for ${supervisor}; falling back to starting an unsupervised daemon:`, error);
    return false;
  }

  const deadline = Date.now() + SUPERVISED_READY_TIMEOUT_MS;
  while (Date.now() < deadline) {
    if (await isDaemonRunningCurrentlyInstalledHappyVersion()) {
      logger.debug('Happy background service is ready (restarted by its supervisor)');
      return true;
    }
    await new Promise(resolve => setTimeout(resolve, SUPERVISED_READY_POLL_INTERVAL_MS));
  }
  logger.warn(`[DAEMON] ${supervisor} did not bring up a current daemon within ${SUPERVISED_READY_TIMEOUT_MS}ms; falling back to starting an unsupervised daemon`);
  return false;
}

/**
 * startDaemon found a daemon of another version running. If a service manager
 * keeps that one up and this process is not that service, restart it through
 * the service manager and exit 0; replacing it from here would leave an
 * unsupervised daemon the service manager then fights. Returns when the
 * caller should go on and replace it itself.
 */
export async function restartRunningDaemonThroughItsSupervisor(ownSupervisor: string | null): Promise<void> {
  const runningState = await readDaemonState();
  if (!runningState?.supervisor || runningState.supervisor === ownSupervisor) return;
  if (await restartDaemonThroughSupervisor(runningState.supervisor)) {
    console.log(`Daemon restarted by ${runningState.supervisor}`);
    process.exit(0);
  }
}

/**
 * The bundle was replaced and this daemon has released its ownership. A
 * supervised daemon exits (75) here so the service manager starts the new
 * bundle and the replacement stays supervised; an unsupervised one returns,
 * and the caller spawns its replacement as upstream does.
 */
export function exitForSupervisor(supervisor: string | null): void {
  const handoff = decideHandoff({ supervisor });
  if (handoff.action !== 'exit-for-supervisor') return;
  logger.debug(`[DAEMON RUN] Exiting with ${handoff.exitCode} so ${supervisor} starts the new daemon`);
  process.exit(handoff.exitCode);
}
