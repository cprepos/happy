/**
 * Our desktop app sessions inside the daemon (docs/plans/happyify-desktop-sync.md),
 * kept out of upstream's daemon/run.ts so merges do not conflict there.
 * run.ts creates this once, before its control server, and calls it from one
 * line per call site:
 *
 *   const desktop = createDesktopDaemon({ ambientEnvironment, spawnTrackedHappyProcess: (o) => spawnTrackedHappyProcess(o) }); // addons
 *   if (options.agent === 'claude-desktop') return desktop.spawnFromPhone(directory, extraEnv); // addons
 *   if (metadata.harness === 'claude-desktop') return desktop.reopen(happySessionId, metadata); // addons
 *   desktop.attachExited(pid); // addons
 *
 * Creating it also hands its hub to the control server's desktop routes
 * (src/addons/desktopRoutes.ts), which register when the server is built.
 */

import type { Metadata } from '@/api/types';
import { claudeCliPath } from '@/claude/claudeLocal';
import { createDesktopHub, openDesktopSession, runDesktopCommand, startDesktopSessionFromPhone } from '@/daemon/desktopHub';
import { desktopRoutesHub } from '@/addons/desktopRoutes';
import { buildSessionChildEnvironment } from '@/daemon/sessionEnvironment';
import type { SpawnSessionResult } from '@/modules/common/registerCommonHandlers';
import { logger } from '@/ui/logger';

/** The part of run.ts's spawnTrackedHappyProcess that the attach spawn uses. */
type TrackedHappySpawner = (options: {
  args: string[];
  cwd: string;
  env: NodeJS.ProcessEnv;
  onSpawned?: (pid: number) => void;
}) => Promise<SpawnSessionResult>;

export type DesktopDaemon = ReturnType<typeof createDesktopDaemon>;

export function createDesktopDaemon({
  ambientEnvironment,
  spawnTrackedHappyProcess,
}: {
  ambientEnvironment: NodeJS.ProcessEnv;
  spawnTrackedHappyProcess: TrackedHappySpawner;
}) {
  // Each adopted desktop session gets a tracked `happy attach` child, which
  // reports itself through /session-started like any other spawn (its
  // metadata.hostPid is its own pid).
  const hub = createDesktopHub({
    spawnAttach: async (request) => {
      let attachPid = 0;
      const result = await spawnTrackedHappyProcess({
        args: [
          'attach',
          '--claude-session', request.claudeSessionId,
          '--transcript', request.transcriptPath,
          '--cwd', request.cwd,
          '--host-pid', String(request.pid),
        ],
        cwd: request.cwd,
        env: buildSessionChildEnvironment(ambientEnvironment),
        onSpawned: (pid) => { attachPid = pid; },
      });
      switch (result.type) {
        case 'success':
          return { type: 'success', happySessionId: result.sessionId, attachPid };
        case 'error':
          return { type: 'error', errorMessage: result.errorMessage };
        case 'requestToApproveDirectoryCreation':
          return { type: 'error', errorMessage: `Desktop session folder ${result.directory} does not exist` };
      }
    },
  });
  desktopRoutesHub.hub = hub;

  return {
    hub,

    /**
     * The desktop app runs the agent itself, so neither tmux nor a Happy
     * child applies: open the session in the desktop and wait for its
     * SessionStart to adopt it (contract "Phone-started session").
     */
    async spawnFromPhone(directory: string, extraEnv: Record<string, string>): Promise<SpawnSessionResult> {
      const result = await startDesktopSessionFromPhone({
        hub,
        directory,
        claudeCommand: [process.execPath, claudeCliPath],
        ttyWrapper: ['script', '-q', '/dev/null'],
        env: buildSessionChildEnvironment(ambientEnvironment, extraEnv),
        runCommand: runDesktopCommand,
      });
      return result.type === 'success'
        ? { type: 'success', sessionId: result.happySessionId }
        : { type: 'error', errorMessage: result.errorMessage };
    },

    /**
     * A desktop chat is run by the desktop app, not by Happy: resuming it
     * means asking the desktop to reopen that Claude session. Its
     * SessionStart re-adopts it, and the mirror's stable tag brings back this
     * same Happy session, unarchived.
     */
    async reopen(happySessionId: string, metadata: Metadata): Promise<SpawnSessionResult> {
      if (!metadata.claudeSessionId || !metadata.path) {
        return { type: 'error', errorMessage: `Claude Desktop session ${happySessionId} has no Claude session id or folder to reopen.` };
      }
      logger.debug(`[DAEMON RUN] Reopening Claude Desktop session ${metadata.claudeSessionId} for ${happySessionId}`);
      const reopened = await openDesktopSession({
        hub,
        claudeSessionId: metadata.claudeSessionId,
        directory: metadata.path,
        claudeCommand: [process.execPath, claudeCliPath],
        ttyWrapper: ['script', '-q', '/dev/null'],
        env: buildSessionChildEnvironment(ambientEnvironment),
        runCommand: runDesktopCommand,
      });
      return reopened.type === 'success'
        ? { type: 'success', sessionId: reopened.happySessionId }
        : { type: 'error', errorMessage: reopened.errorMessage };
    },

    /** A tracked child exited; if it was a desktop mirror's attach, its session ends. */
    attachExited(pid: number): void {
      hub.attachExited(pid);
    },
  };
}
