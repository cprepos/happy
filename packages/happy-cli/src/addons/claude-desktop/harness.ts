/**
 * The desktop app's entry in the addons harness registry
 * (src/addons/harnesses/registry.ts): its subcommands and how the CLI finds it.
 *
 * Everything else of the desktop app mirror lives in this folder too, and
 * upstream calls it from one marked line each:
 *
 * - daemon/run.ts: ./daemon.ts (createDesktopDaemon, spawnFromPhone, reopen, attachExited);
 * - daemon/controlServer.ts: ./routes.ts (registerDesktopRoutes);
 * - api/apiSession.ts: ./mirrorDedupe.ts (desktopMirrorMessage);
 * - claude/runClaude.ts: ./forkTitle.ts (keepForkedConversationTitle).
 */

import type { HarnessAddon } from '@/addons/harnesses/types';
import { detectClaudeDesktop } from './detect';

export const desktopHarness: HarnessAddon = {
  name: 'claude-desktop',
  // Loaded on use: the commands pull in auth and the daemon, which detectCLI's
  // and acpAgentConfig's callers must not import through the registry.
  commands: [
    // `happy attach`: mirror a desktop session (started by the daemon).
    ['attach', async (args) => (await import('./attachCommand')).runAttachCommand(args)],
    // `happy desktop install | uninstall | status`.
    ['desktop', async (args) => (await import('./command')).handleDesktopCommand(args.slice(1))],
  ],
  detect: detectClaudeDesktop,
};
