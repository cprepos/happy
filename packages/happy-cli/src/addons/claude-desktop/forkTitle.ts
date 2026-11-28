/**
 * Keep the conversation's title on a resumed or forked Claude conversation.
 * Such a conversation starts a new Happy session with no summary, while its
 * transcript still carries the title Claude Code (ai-title) or the desktop app
 * (custom-title) gave it. Side chats start empty and stay untitled, so
 * runClaude.ts calls this for the others only, in one line:
 *
 *   if (!isSideChat) await keepForkedConversationTitle(session, forkClaudeSessionId, workingDirectory); // addons
 */

import { join } from 'node:path';
import type { ApiSessionClient } from '@/api/apiSession';
import { getProjectPath } from '@/claude/utils/path';
import { logger } from '@/ui/logger';
import { createDesktopTitleReader } from './title';

export async function keepForkedConversationTitle(
    session: ApiSessionClient,
    forkClaudeSessionId: string,
    workingDirectory: string,
): Promise<void> {
    const title = await createDesktopTitleReader({
        claudeSessionId: forkClaudeSessionId,
        transcriptPath: join(getProjectPath(workingDirectory), `${forkClaudeSessionId}.jsonl`),
    }).read();
    if (title) {
        session.updateMetadata((meta) => meta.summary ? meta : { ...meta, summary: { text: title, updatedAt: Date.now() } });
        logger.debug(`[FORK BACKFILL] Kept the conversation title: ${title}`);
    }
}
