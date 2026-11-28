/**
 * Our one live owner per session, kept out of upstream files so upstream
 * merges do not conflict there. The lock itself is daemon/sessionOwnerLock.ts;
 * this file is everything the upstream files call into, each in one line
 * marked `// addons`:
 *
 *   api/api.ts            sessionSyncClient: ownedSessionClient(session, () => new ApiSessionClient(...))
 *   api/apiSession.ts     readonly transcriptOwner = createTranscriptOwnerGate();
 *                         if (!this.transcriptOwner.admit(body)) return;   (local transcript forward)
 *                         this.emit('closed');                            (end of close())
 *   claude/runClaude.ts   claimSessionOwnershipOrExit(response.id);
 *                         if (!session.transcriptOwner.admit(raw)) return;
 *   resume/handleResumeCommand.ts  if (sessionAlreadyRunning(id)) return;
 *   daemon/run.ts         isTrackedOwnerAlive, adoptLiveSessionOwner(s), sessionWebhookOwner,
 *                         adoptOwnerOfExitedReconnectChild, adoptIfLiveOwner, stopAdoptedOwnerGroup
 *
 * Upstream's guard (daemon/sessionLiveness.ts, hasPersistedProcessConflict)
 * refuses a second daemon resume while a saved hostPid may still be alive. It
 * does not stop a terminal `happy` or `happy resume` from attaching a second
 * process, and it never tells the daemon who the owner is. Two processes on
 * one session both answer every phone message and both forward the
 * transcript, so replies post twice. The lock and the gate below stop that.
 */

import type { ApiSessionClient } from '@/api/apiSession';
import type { Session } from '@/api/types';
import type { RawJSONLines } from '@/claude/types';
import { logger } from '@/ui/logger';
import { isPidAlive } from '@/daemon/sessionLiveness';
import {
    claimSessionOwnershipOrExit,
    isProcessIdentityAlive,
    isSessionLockHeldByThisProcess,
    readLiveSessionOwner,
    type SessionOwnerRecord,
} from '@/daemon/sessionOwnerLock';
import type { TrackedSession } from '@/daemon/types';

declare module '../daemon/types' {
    interface TrackedSession {
        /**
         * Start time of the live owner recorded in the session's lock. Set for
         * entries the daemon did not spawn in this lifetime, so a reused pid is
         * not mistaken for the owner.
         */
        ownerStartTime?: string | null;
        /** Who started the adopted owner, from its lock record ('daemon' or 'terminal'). */
        ownerStartedBy?: string;
    }
}

// ─── Session client (api.ts, apiSession.ts) ───

/**
 * Gate on every local transcript entry a session client forwards: only while
 * this process still holds the session lock, and only once per transcript
 * uuid. Two processes forwarding one transcript is how replies get posted
 * twice. Once the lock names another process, forwarding stops for good.
 */
export interface TranscriptOwnerGate {
    /** Make forwarding depend on `check`; null stops checking (a deliberate close). */
    track(sessionId: string, check: (() => boolean) | null): void;
    admit(body: RawJSONLines): boolean;
}

const MAX_FORWARDED_UUIDS = 10_000;

export function createTranscriptOwnerGate(): TranscriptOwnerGate {
    /** Transcript entry uuids already forwarded by this process, oldest first. */
    const forwarded = new Set<string>();
    let trackedSessionId = '';
    /** Whether this process still owns the session; null when ownership is not tracked. */
    let check: (() => boolean) | null = null;
    let stopped = false;
    return {
        track(sessionId, ownershipCheck) {
            trackedSessionId = sessionId;
            check = ownershipCheck;
        },
        admit(body) {
            if (stopped) return false;
            if (check && !check()) {
                stopped = true;
                logger.warn(`[SESSION OWNER] Process ${process.pid} no longer holds the lock for session ${trackedSessionId}; it will not forward any more transcript entries.`);
                return false;
            }
            const uuid = (body as { uuid?: unknown }).uuid;
            if (typeof uuid !== 'string') return true;
            if (forwarded.has(uuid)) {
                logger.debug(`[API] Skipping transcript entry ${uuid}: already forwarded`);
                return false;
            }
            forwarded.add(uuid);
            if (forwarded.size > MAX_FORWARDED_UUIDS) {
                const oldest = forwarded.values().next().value;
                if (oldest !== undefined) forwarded.delete(oldest);
            }
            return true;
        },
    };
}

/**
 * Take the session's owner lock, then build its client. If another live
 * process owns the session, this exits (code 0) before a socket is opened.
 * Closing the client gives the lock up on purpose; that is not lost ownership.
 */
export function ownedSessionClient(session: Session, create: () => ApiSessionClient): ApiSessionClient {
    const release = claimSessionOwnershipOrExit(session.id);
    const client = create();
    client.transcriptOwner.track(session.id, () => isSessionLockHeldByThisProcess(session.id));
    client.once('closed', () => {
        client.transcriptOwner.track(session.id, null);
        release();
    });
    return client;
}

// ─── happy resume (handleResumeCommand.ts) ───

/** True (and says so) when a live process already serves the session: a second one would answer every message again. */
export function sessionAlreadyRunning(sessionId: string): boolean {
    const owner = readLiveSessionOwner(sessionId);
    if (!owner) return false;
    console.log(`Session ${sessionId} is already running (pid ${owner.pid}); not starting another.`);
    return true;
}

// ─── Daemon (run.ts) ───

/**
 * A tracked entry is the live owner only while its pid is alive and, for
 * entries this daemon did not spawn, still the process that took the lock.
 */
export function isTrackedOwnerAlive(pid: number, session: TrackedSession | undefined): boolean {
    if (!isPidAlive(pid)) return false;
    if (session?.childProcess || session?.ownerStartTime === undefined) return true;
    return isProcessIdentityAlive(pid, session.ownerStartTime);
}

/**
 * The session's lock names its one live owner. Track that process instead of
 * starting another one, whoever started it.
 */
export function adoptLiveSessionOwner(
    pidToTrackedSession: Map<number, TrackedSession>,
    sessionIdToFinishedSession: Map<string, TrackedSession>,
    happySessionId: string,
    owner: SessionOwnerRecord,
): TrackedSession {
    const existing = pidToTrackedSession.get(owner.pid);
    if (existing && existing.happySessionId === happySessionId) {
        existing.ownerStartTime ??= owner.startTime;
        existing.ownerStartedBy ??= owner.startedBy;
        return existing;
    }
    const known = sessionIdToFinishedSession.get(happySessionId);
    const adopted: TrackedSession = {
        startedBy: 'adopted',
        pid: owner.pid,
        happySessionId,
        happySessionMetadataFromLocalWebhook: known?.happySessionMetadataFromLocalWebhook,
        encryption: known?.encryption,
        ownerStartTime: owner.startTime,
        ownerStartedBy: owner.startedBy,
    };
    pidToTrackedSession.set(owner.pid, adopted);
    logger.debug(`[DAEMON RUN] Adopted live owner PID ${owner.pid} (started by ${owner.startedBy}) of session ${happySessionId}`);
    return adopted;
}

/** At daemon boot: adopt every persisted session whose lock owner is alive. */
export function adoptLiveSessionOwners(sessionIds: string[], adopt: (happySessionId: string, owner: SessionOwnerRecord) => unknown): void {
    for (const id of sessionIds) {
        const owner = readLiveSessionOwner(id);
        if (owner) adopt(id, owner);
    }
}

/** Resume: a live lock owner is the session. Adopt it and report true; never start a second one. */
export function adoptIfLiveOwner(happySessionId: string, adopt: (happySessionId: string, owner: SessionOwnerRecord) => unknown): boolean {
    const owner = readLiveSessionOwner(happySessionId);
    if (!owner) return false;
    adopt(happySessionId, owner);
    return true;
}

export type SessionWebhookOwner =
    | { ignore: true }
    | {
        ignore: false;
        /** The lock's live owner (this pid), or null for a lockless CLI. */
        liveOwner: SessionOwnerRecord | null;
        /** Register in memory only: another live process already holds the persisted hostPid. */
        keepPersistedOwner: boolean;
    };

/**
 * A session reported in from `pid`. The lock names the session's one live
 * owner; any other process reporting for it (a stray that inherited reconnect
 * values, a duplicate that lost the lock race) is ignored, or the daemon and
 * its persisted hostPid would point at the wrong process. Dead entries for the
 * session are dropped through `onDead`. Without a lock, a second live process
 * must not replace the persisted hostPid of the one already tracked.
 */
export function sessionWebhookOwner(
    sessionId: string,
    pid: number,
    pidToTrackedSession: Map<number, TrackedSession>,
    onDead: (pid: number) => void,
): SessionWebhookOwner {
    const liveOwner = readLiveSessionOwner(sessionId);
    if (liveOwner && liveOwner.pid !== pid) {
        logger.debug(`[DAEMON RUN] Ignoring webhook for session ${sessionId} from PID ${pid}: the session lock is held by live PID ${liveOwner.pid}`);
        return { ignore: true };
    }
    let otherLiveTrackedOwner: number | undefined;
    for (const [otherPid, other] of Array.from(pidToTrackedSession.entries())) {
        if (otherPid === pid || other.happySessionId !== sessionId) continue;
        if (!isTrackedOwnerAlive(otherPid, other)) {
            onDead(otherPid);
            continue;
        }
        otherLiveTrackedOwner = otherPid;
    }
    const keepPersistedOwner = !liveOwner && otherLiveTrackedOwner !== undefined;
    if (keepPersistedOwner) {
        logger.debug(`[DAEMON RUN] Session ${sessionId} already has live tracked PID ${otherLiveTrackedOwner}; registering PID ${pid} in memory only`);
    }
    return { ignore: false, liveOwner, keepPersistedOwner };
}

/** Lock-owner fields for a tracked entry registered from a webhook. */
export function ownerFields(liveOwner: SessionOwnerRecord | null): Pick<TrackedSession, 'ownerStartTime' | 'ownerStartedBy'> {
    return liveOwner ? { ownerStartTime: liveOwner.startTime, ownerStartedBy: liveOwner.startedBy } : {};
}

/**
 * A reconnect child that finds another live owner holding the session lock
 * exits without reporting in. The session is running, so the resume
 * succeeded: track that owner and resolve the waiting resume with it. Returns
 * true when it handled the exit.
 */
export function adoptOwnerOfExitedReconnectChild({
    exitedPid,
    reconnect,
    pidToAwaiter,
    adopt,
    onChildExited,
}: {
    exitedPid: number;
    reconnect: Pick<TrackedSession, 'happySessionId' | 'happySessionMetadataFromLocalWebhook' | 'encryption'> | undefined;
    pidToAwaiter: Map<number, (session: TrackedSession) => void>;
    adopt: (happySessionId: string, owner: SessionOwnerRecord) => TrackedSession;
    onChildExited: (pid: number, options: { sessionStillRunning: boolean }) => void;
}): boolean {
    const awaiter = pidToAwaiter.get(exitedPid);
    const happySessionId = reconnect?.happySessionId;
    if (!awaiter || !happySessionId) return false;
    const owner = readLiveSessionOwner(happySessionId);
    if (!owner || owner.pid === exitedPid) return false;
    logger.debug(`[DAEMON RUN] Reconnect child ${exitedPid} exited because live PID ${owner.pid} owns session ${happySessionId}`);
    pidToAwaiter.delete(exitedPid);
    const adopted = adopt(happySessionId, owner);
    adopted.happySessionMetadataFromLocalWebhook ??= reconnect.happySessionMetadataFromLocalWebhook;
    adopted.encryption ??= reconnect.encryption;
    awaiter(adopted);
    onChildExited(exitedPid, { sessionStillRunning: true });
    return true;
}

/**
 * Stop an adopted owner the daemon spawned before a restart. It still leads
 * its own process group (it was spawned detached), so signal the group to
 * reach the agent backend too. Returns false when `session` is not such an
 * owner, so the caller's own stop applies.
 */
export function stopAdoptedOwnerGroup(pid: number, session: TrackedSession, sessionId: string): boolean {
    if (session.startedBy !== 'adopted' || session.ownerStartedBy !== 'daemon' || process.platform === 'win32') return false;
    try {
        process.kill(-pid, 'SIGTERM');
        logger.debug(`[DAEMON RUN] Sent SIGTERM to process group of adopted session ${sessionId}`);
    } catch (error) {
        logger.debug(`[DAEMON RUN] Group kill failed for adopted session ${sessionId}, falling back:`, error);
        try {
            process.kill(pid, 'SIGTERM');
        } catch (fallbackError) {
            logger.debug(`[DAEMON RUN] Failed to kill adopted session PID ${pid}:`, fallbackError);
        }
    }
    return true;
}
