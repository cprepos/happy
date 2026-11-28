/**
 * `happy attach`: mirror a Claude session owned by the desktop app. Started
 * by the daemon from the happy plugin's SessionStart hook (POST /desktop/adopt);
 * registered in src/addons/harnesses/registry.ts through ./harness.ts.
 */

import { authAndSetupMachineIfNeeded } from '@/ui/auth';

export async function runAttachCommand(args: string[]): Promise<void> {
  const { runClaudeDesktopAttach } = await import('./attach');

  let claudeSessionId: string | undefined;
  let transcriptPath: string | undefined;
  let cwd: string | undefined;
  let hostPid: number | undefined;
  for (let i = 1; i < args.length; i++) {
    if (args[i] === '--claude-session') {
      claudeSessionId = args[++i];
    } else if (args[i] === '--transcript') {
      transcriptPath = args[++i];
    } else if (args[i] === '--cwd') {
      cwd = args[++i];
    } else if (args[i] === '--host-pid') {
      hostPid = Number(args[++i]);
    } else {
      throw new Error(`happy attach: unknown argument ${args[i]}`);
    }
  }
  if (!claudeSessionId || !transcriptPath || !cwd || !hostPid || !Number.isInteger(hostPid)) {
    throw new Error('Usage: happy attach --claude-session <id> --transcript <path> --cwd <cwd> --host-pid <pid>');
  }

  const { credentials } = await authAndSetupMachineIfNeeded();
  await runClaudeDesktopAttach(credentials, { claudeSessionId, transcriptPath, cwd, hostPid });
}
