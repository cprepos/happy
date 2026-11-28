/**
 * The addons harness registry: every harness of ours (src/addons/<harness>/)
 * registers here once, and upstream's lookups ask the registry in one marked
 * line each:
 *
 * - index.ts help text: `harnessUsage`;
 * - detectCLI.ts: `...harnessAvailability()`;
 * - acpAgentConfig.ts: `resolveKnownAcpCommand(agentName, known.command)`;
 * - index.ts command line: `runAddonCommand` (./commands.ts), over
 *   `harnessCommands` (`happy opencode`, `happy attach`, `happy desktop`).
 *
 * The runners' own hooks (runAcp, AcpBackend, runAgy, AgyBackend) go through
 * src/addons/acp/ and src/addons/agy/.
 */

import { agyHarness } from '@/addons/agy/harness';
import { desktopHarness } from '@/addons/claude-desktop/harness';
import { opencodeHarness } from '@/addons/opencode/harness';
import type { HarnessAddon } from './types';

const HARNESSES: readonly HarnessAddon[] = [agyHarness, opencodeHarness, desktopHarness];

type HarnessCommand = [string, (args: string[]) => Promise<void>];

/** `happy <name>` subcommands of ours, for the addons command map (./commands.ts). */
export const harnessCommands: HarnessCommand[] = HARNESSES
  .flatMap((harness): HarnessCommand[] => [
    ...(harness.command ? [[harness.name, harness.command] as HarnessCommand] : []),
    ...(harness.commands ?? []),
  ]);

/** Which of our harnesses are installed; spread into detectCLI's answer. */
export function harnessAvailability(): { opencode: boolean; 'claude-desktop': boolean } {
  return {
    opencode: opencodeHarness.detect?.() ?? false,
    'claude-desktop': desktopHarness.detect?.() ?? false,
  };
}

/** The command to start a known ACP agent with: ours resolve an absolute path. */
export function resolveKnownAcpCommand(agentName: string, command: string): string {
  return HARNESSES.find((harness) => harness.name === agentName)?.acpCommand?.() ?? command;
}

/** Usage lines for our harness subcommands, shown under `happy agy` in `happy --help`. */
export const harnessUsage = HARNESSES.flatMap((harness) => harness.usage ?? []).join('\n');

/** `happy agy --resume <id>`, read by index.ts's agy branch. */
export { agyResumeConversationId } from '@/addons/agy/cliArgs';
