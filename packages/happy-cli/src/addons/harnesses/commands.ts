/**
 * The addons command map: our `happy <subcommand>`s, kept out of upstream's
 * src/index.ts so merges do not conflict in its command chain. index.ts tries
 * these first, in one line, before its own chain:
 *
 *   if (await runAddonCommand(args)) return // addons
 *
 * Each harness registers its subcommands in ./registry.ts.
 *
 * Errors print and exit 1, as upstream's own subcommands do.
 */

import chalk from 'chalk';
import { harnessCommands } from '@/addons/harnesses/registry';

const addonCommands = new Map<string, (args: string[]) => Promise<void>>(harnessCommands);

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
