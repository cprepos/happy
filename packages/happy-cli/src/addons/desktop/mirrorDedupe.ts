/**
 * The desktop app mirror (`happy attach`) posts every desktop transcript entry
 * with message ids derived from the entry itself, so two attach processes for
 * one desktop chat cannot post a reply twice.
 *
 * The server keeps one message per (session, localId): a POST that repeats a
 * localId the session already has creates nothing (happy-server
 * v3SessionRoutes.ts, happy-server-rs writer.rs). Each process normally picks
 * a random localId per message; here, while one transcript entry is being
 * forwarded, each message gets
 *
 *     desktop-mirror:<entry uuid>:<event type>:<n>
 *
 * (n counts that event type within the entry). A second process forwarding
 * the same entry posts the same ids, and the server drops its copies.
 *
 * Turn ids are made stable the same way: the turn that starts on entry U is
 * `turnIdFor(U)` in every process, so both processes' messages for a turn
 * carry the same turn whichever of them reached the server first.
 *
 * Hooks, one line each, marked `// addons`:
 *   claude/runClaudeDesktopAttach.ts  dedupe.forward(entry, () => session.sendClaudeSessionMessageFromLocalTranscript(entry))
 *   api/apiSession.ts                 enqueueMessage: desktopMirrorMessage(content) ?? randomUUID()
 *
 * The entry being forwarded is carried in AsyncLocalStorage, so only messages
 * enqueued by that forward (including after its image uploads) are touched;
 * history loads and anything else the session sends keep random ids.
 */

import { AsyncLocalStorage } from 'node:async_hooks';
import { createHash } from 'node:crypto';

import { logger } from '@/ui/logger';

interface ForwardContext {
    entryUuid: string;
    turns: Map<string, string>;
    /** Messages seen so far in this entry, per event type. */
    ordinals: Map<string, number>;
}

const forwarding = new AsyncLocalStorage<ForwardContext>();

const LOCAL_ID_PREFIX = 'desktop-mirror';
const MAX_FORWARDED_UUIDS = 10_000;

export function turnIdFor(entryUuid: string): string {
    const digest = createHash('sha256').update(`${LOCAL_ID_PREFIX}-turn:${entryUuid}`).digest('hex');
    return `c${digest.slice(0, 23)}`;
}

export interface DesktopMirrorDedupe {
    /**
     * Forward one transcript entry through `send`. Returns false, without
     * sending, when this process already forwarded the entry.
     */
    forward(entry: unknown, send: () => Promise<void>): Promise<boolean>;
}

export function createDesktopMirrorDedupe(): DesktopMirrorDedupe {
    /** Entry uuids this process forwarded, oldest first. */
    const forwarded = new Set<string>();
    /** This process's turn ids (random, from the mapper) to the stable ones. */
    const turns = new Map<string, string>();
    return {
        async forward(entry, send) {
            const uuid = (entry as { uuid?: unknown } | null)?.uuid;
            if (typeof uuid !== 'string' || uuid.length === 0) {
                await send();
                return true;
            }
            if (forwarded.has(uuid)) {
                logger.debug(`[ATTACH] Transcript entry ${uuid} already forwarded by this process`);
                return false;
            }
            forwarded.add(uuid);
            if (forwarded.size > MAX_FORWARDED_UUIDS) {
                const oldest = forwarded.values().next().value;
                if (oldest !== undefined) forwarded.delete(oldest);
            }
            await forwarding.run({ entryUuid: uuid, turns, ordinals: new Map() }, send);
            return true;
        },
    };
}

/**
 * apiSession.ts hook, called with each message before it is encrypted. Outside
 * a mirror forward it does nothing and returns undefined (the caller picks a
 * random localId). Inside one, it gives a session envelope its stable turn id
 * (in place) and returns the message's stable localId.
 */
export function desktopMirrorMessage(content: unknown): string | undefined {
    const context = forwarding.getStore();
    if (!context) return undefined;
    const message = content as { role?: unknown; content?: { turn?: unknown; ev?: { t?: unknown } } } | null;
    if (message?.role !== 'session' || !message.content || typeof message.content !== 'object') return undefined;
    const envelope = message.content;
    const eventType = typeof envelope.ev?.t === 'string' ? envelope.ev.t : 'event';

    if (typeof envelope.turn === 'string') {
        if (eventType === 'turn-start' && !context.turns.has(envelope.turn)) {
            context.turns.set(envelope.turn, turnIdFor(context.entryUuid));
        }
        const stable = context.turns.get(envelope.turn);
        if (eventType === 'turn-end') context.turns.delete(envelope.turn);
        if (stable) envelope.turn = stable;
    }

    const n = context.ordinals.get(eventType) ?? 0;
    context.ordinals.set(eventType, n + 1);
    return `${LOCAL_ID_PREFIX}:${context.entryUuid}:${eventType}:${n}`;
}
