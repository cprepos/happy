/**
 * The second half of our resume-in-place (see reconnectedSession.ts), kept out
 * of the runners so upstream merges do not conflict there. Once a runner has
 * its ApiSessionClient for a reconnected session, this un-archives it and
 * skips replaying the messages the session already holds, and backfills the
 * local agent instance id when the session has none. A runner calls it in
 * one line right after it makes the client:
 *
 *   reopenReconnectedSession(session, sessionEnv.reconnect); // addons
 *
 * `extra` is merged into the session's metadata with it, for values the
 * runner records at launch that the session must carry from now on.
 */

import type { ApiSessionClient } from '@/api/apiSession';
import type { Metadata } from '@/api/types';
import type { SessionReconnectEnv } from '@/daemon/sessionEnvironment';
import { withAgentInstanceId } from '@/addons/agentInstance';

export function reopenReconnectedSession(
  session: ApiSessionClient,
  reconnect: SessionReconnectEnv | null,
  extra: Partial<Metadata> = {},
): void {
  if (!reconnect) {
    return;
  }
  session.suppressNextArchiveSignal();
  session.skipExistingMessages();
  // Runs again on the server copy after a version mismatch, so the backfilled
  // agent instance id is applied here, not beforehand.
  session.updateMetadata((currentMetadata) => withAgentInstanceId({
    ...currentMetadata,
    lifecycleState: 'running',
    archivedBy: undefined,
    ...extra,
  }));
}
