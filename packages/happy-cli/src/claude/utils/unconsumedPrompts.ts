import { randomUUID } from 'node:crypto';
import type { SDKMessage } from '../sdk';

/**
 * Prompts handed to Claude Code that no turn has taken yet.
 *
 * A prompt that arrives while Claude Code runs a turn of its own (a task
 * notification, a plan step) waits in Claude Code's in-memory queue. When that
 * turn ends by a denied tool or a stop, the process is torn down and the
 * prompt is gone, so the launcher puts these back on its own queue.
 *
 * Each prompt is sent with a uuid. It counts as taken once Claude Code says a
 * turn has it: a `command_lifecycle` frame for it (`started` when a turn takes
 * it, as its prompt or folded in between tool rounds), or its uuid in the
 * `user_message_uuid(s)` stamp of a top-level assistant message or result.
 */
export function createUnconsumedPrompts<T>(): {
    /** Track a prompt about to be sent; returns the uuid to send it with. */
    handOver: (prompt: T) => string;
    observe: (message: SDKMessage) => void;
    /**
     * The prompts no turn took, in the order they were sent, and forget them.
     * Empty when this run never reported taking any prompt (an older Claude
     * Code, or one that never got going): putting prompts back then could
     * relaunch the same prompt forever.
     */
    take: () => T[];
} {
    const prompts = new Map<string, T>();
    let reported = false;
    return {
        handOver: (prompt) => {
            const uuid = randomUUID();
            prompts.set(uuid, prompt);
            return uuid;
        },
        observe: (message) => {
            // command_lifecycle is not in the SDK's message types yet.
            const m = message as {
                type: string;
                state?: string;
                command_uuid?: string;
                parent_tool_use_id?: string | null;
                user_message_uuid?: string;
                user_message_uuids?: string[];
            };
            let uuids: (string | undefined)[] = [];
            if (m.type === 'command_lifecycle' && (m.state === 'started' || m.state === 'completed')) {
                uuids = [m.command_uuid];
            } else if ((m.type === 'assistant' || m.type === 'result') && !m.parent_tool_use_id) {
                uuids = [m.user_message_uuid, ...(m.user_message_uuids ?? [])];
            }
            for (const uuid of uuids) {
                if (!uuid) continue;
                reported = true;
                prompts.delete(uuid);
            }
        },
        take: () => {
            const untaken = reported ? [...prompts.values()] : [];
            prompts.clear();
            return untaken;
        },
    };
}
