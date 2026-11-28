/**
 * Our additions to upstream's agy runner (src/agy/runAgy.ts), kept here so
 * upstream merges do not conflict there. runAgy calls in with one line each,
 * marked `// addons`:
 *
 * - `happy agy --resume <id>` continues that agy conversation: it is recorded
 *   as the session's agyConversationId from the start (also on a reconnected
 *   session) and handed to AgyBackend for the first turn;
 * - once the first turn pins a conversation, it is recorded so the session can
 *   be resumed later (app Resume, `happy resume`);
 * - each turn's environment carries the session id, so MCP servers agy starts
 *   (the browser bridge) know which chat they serve.
 */

import type { ApiSessionClient } from '@/api/apiSession';
import type { Metadata } from '@/api/types';
import type { AgyBackendAddonOptions } from '@/addons/agy/backend';
import { happySessionEnv } from '@/utils/happySessionEnv';

export interface AgyRunAddonOptions {
  /** agy conversation id to continue (`happy agy --resume <id>`). */
  resumeConversationId?: string;
}

/** The metadata a resumed agy session carries from launch. */
export function agyResumeMetadata(opts: AgyRunAddonOptions): Partial<Metadata> {
  return opts.resumeConversationId ? { agyConversationId: opts.resumeConversationId } : {};
}

/** AgyBackend options of ours. `session` answers the current session, which reconnects swap. */
export function agyBackendOptions(
  opts: AgyRunAddonOptions,
  session: () => ApiSessionClient,
  sessionId: string | undefined,
): AgyBackendAddonOptions {
  return {
    conversationId: opts.resumeConversationId ?? null,
    env: happySessionEnv(sessionId),
    onConversationId: (conversationId) => {
      session().updateMetadata((currentMetadata) => ({
        ...currentMetadata,
        agyConversationId: conversationId,
      }));
    },
  };
}
