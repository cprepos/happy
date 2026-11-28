/**
 * Our desktop app subcommands, kept out of upstream's src/index.ts so merges
 * do not conflict in its command chain. index.ts tries these first, in one
 * line, before its own chain:
 *
 *   if (await runAddonCommand(args)) return // addons
 *
 * - `happy attach`: mirror a Claude session owned by the desktop app. Started
 *   by the daemon from the happy plugin's SessionStart hook (POST /desktop/adopt).
 * - `happy desktop install | uninstall | status` (src/commands/desktop.ts).
 * - `happy opencode` (src/addons/harnessCommands.ts).
 *
 * Errors print and exit 1, as upstream's own subcommands do.
 */

import chalk from 'chalk';
import { authAndSetupMachineIfNeeded } from '@/ui/auth';
import { handleDesktopCommand } from '@/commands/desktop';
import { runOpencodeCommand } from '@/addons/harnessCommands';

async function runAttachCommand(args: string[]): Promise<void> {
  const { runClaudeDesktopAttach } = await import('@/claude/runClaudeDesktopAttach');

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

const addonCommands = new Map<string, (args: string[]) => Promise<void>>([
  ['attach', runAttachCommand],
  ['desktop', (args) => handleDesktopCommand(args.slice(1))],
  ['opencode', runOpencodeCommand],
]);

/**
 * Runs `args` when its subcommand is one of ours and returns true; returns
 * false, having done nothing, for every other command line.
 */
export async function runAddonCommand(args: string[]): Promise<boolean> {
  const command = addonCommands.get(args[0]);
  if (!command) return false;
  try {
    await command(args);
  } catch (error) {
    console.error(chalk.red('Error:'), error instanceof Error ? error.message : 'Unknown error');
    if (process.env.DEBUG) {
      console.error(error);
    }
    process.exit(1);
  }
  return true;
}
