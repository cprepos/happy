/**
 * Our resume-in-place, kept out of the runners so upstream merges do not
 * conflict there. The daemon launches a runner with HAPPY_RECONNECT_* to
 * take an existing Happy session over instead of making a new one; this is
 * that session as `getOrCreateSession` would have answered it, or null when
 * the runner was launched fresh. A runner calls it in one line:
 *
 *   const response = reconnectedSession(sessionEnv.reconnect, metadata, state, log)
 *     ?? await api.getOrCreateSession({ tag: sessionTag, metadata, state });
 */

import { decodeBase64 } from '@/api/encryption';
import type { AgentState, Metadata, Session } from '@/api/types';
import type { SessionReconnectEnv } from '@/daemon/sessionEnvironment';

export function reconnectedSession(
  reconnect: SessionReconnectEnv | null,
  metadata: Metadata,
  state: AgentState | null,
  log?: (message: string) => void,
): Session | null {
  if (!reconnect) {
    return null;
  }
  log?.(`Reconnecting to existing session ${reconnect.sessionId}`);
  return {
    id: reconnect.sessionId,
    seq: reconnect.seq,
    encryptionKey: decodeBase64(reconnect.keyBase64),
    encryptionVariant: reconnect.variant,
    metadata,
    metadataVersion: reconnect.metadataVersion,
    agentState: state,
    agentStateVersion: reconnect.agentStateVersion,
  };
}
