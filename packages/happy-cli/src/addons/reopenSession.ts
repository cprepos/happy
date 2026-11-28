/**
 * The second half of our resume-in-place (see reconnectedSession.ts), kept out
 * of the runners so upstream merges do not conflict there. Once a runner has
 * its ApiSessionClient for a reconnected session, this un-archives it and
 * skips replaying the messages the session already holds. A runner calls it in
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
  session.updateMetadata((currentMetadata) => ({
    ...currentMetadata,
    lifecycleState: 'running',
    archivedBy: undefined,
    ...extra,
  }));
}
