/**
 * OpenCode's entry in the addons harness registry
 * (src/addons/harnesses/registry.ts): its subcommand, how the CLI finds it,
 * its ACP binary and its help lines.
 */

import type { HarnessAddon } from '@/addons/harnesses/types';
import { findOpencodeBin, resolveOpencodeBin } from './constants';

export const opencodeHarness: HarnessAddon = {
  name: 'opencode',
  // Loaded on use: the command pulls in auth and the daemon, which detectCLI's
  // and acpAgentConfig's callers must not import through the registry.
  command: async (args) => (await import('./command')).runOpencodeCommand(args),
  detect: () => findOpencodeBin() !== undefined,
  // The installer puts the binary where a daemon's PATH often misses it.
  acpCommand: resolveOpencodeBin,
  usage: [
    '  happy opencode          Start OpenCode (its TUI here, mirrored to the app)',
    '  happy opencode --resume <id> Continue an OpenCode session (same chat in the app),',
    '                            or reattach to a running one',
    '  happy opencode --resume <id> --restart',
    '                          Restart a running session on the installed CLI, keeping',
    '                            its context and chat; runs in the background, and',
    '                            opens its TUI when run in a terminal',
    '  happy opencode --acp    Start OpenCode without the TUI (ACP)',
    '  happy opencode --ask-permissions  Ask before tools run (default: auto-approve,',
    '                            like opencode --auto; also --permission-mode ask|auto)',
  ],
};
