/**
 * Where our known ACP agents' binaries are, kept out of upstream's
 * acpAgentConfig.ts so upstream merges do not conflict there. Some installers
 * put the binary somewhere a daemon's PATH often misses; for those agents the
 * resolver answers an absolute path when the bare name would fail.
 * acpAgentConfig calls it in one line:
 *
 *   command: resolveKnownAcpCommand(agentName, known.command), // addons
 */

import { resolveOpencodeBin } from '@/addons/opencode/constants';

const KNOWN_ACP_COMMAND_RESOLVERS: Partial<Record<string, () => string>> = {
  opencode: resolveOpencodeBin,
};

export function resolveKnownAcpCommand(agentName: string, command: string): string {
  return KNOWN_ACP_COMMAND_RESOLVERS[agentName]?.() ?? command;
}
