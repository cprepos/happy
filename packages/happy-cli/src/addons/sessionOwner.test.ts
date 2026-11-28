import { describe, expect, it, vi, beforeEach } from 'vitest';
import type { TrackedSession } from '@/daemon/types';
import type { SessionOwnerRecord } from '@/daemon/sessionOwnerLock';

const mocks = vi.hoisted(() => ({
    readLiveSessionOwner: vi.fn<(id: string) => SessionOwnerRecord | null>(() => null),
    isPidAlive: vi.fn<(pid: number) => boolean>(() => true),
}));

vi.mock('@/daemon/sessionOwnerLock', () => ({
    readLiveSessionOwner: mocks.readLiveSessionOwner,
    isProcessIdentityAlive: vi.fn(() => true),
    claimSessionOwnershipOrExit: vi.fn(() => () => {}),
    isSessionLockHeldByThisProcess: vi.fn(() => true),
}));
vi.mock('@/daemon/sessionLiveness', () => ({ isPidAlive: mocks.isPidAlive }));
vi.mock('@/ui/logger', () => ({ logger: { debug: vi.fn(), warn: vi.fn() } }));

import {
    adoptLiveSessionOwner,
    adoptOwnerOfExitedReconnectChild,
    createTranscriptOwnerGate,
    sessionWebhookOwner,
} from './sessionOwner';

const owner = (pid: number): SessionOwnerRecord => ({
    pid, startTime: `start-${pid}`, sessionId: 's1', acquiredAt: 1, cliVersion: 't', startedBy: 'daemon',
});

beforeEach(() => {
    mocks.readLiveSessionOwner.mockReset().mockReturnValue(null);
    mocks.isPidAlive.mockReset().mockReturnValue(true);
});

describe('transcript owner gate', () => {
    it('forwards a uuid once, and stops for good once ownership is lost', () => {
        const gate = createTranscriptOwnerGate();
        let owned = true;
        gate.track('s1', () => owned);
        expect(gate.admit({ uuid: 'a' } as never)).toBe(true);
        expect(gate.admit({ uuid: 'a' } as never)).toBe(false);
        owned = false;
        expect(gate.admit({ uuid: 'b' } as never)).toBe(false);
        owned = true;
        expect(gate.admit({ uuid: 'c' } as never)).toBe(false);
    });
});

describe('daemon owner helpers', () => {
    it('ignores a webhook from a process that is not the lock owner', () => {
        mocks.readLiveSessionOwner.mockReturnValue(owner(10));
        expect(sessionWebhookOwner('s1', 20, new Map(), vi.fn())).toEqual({ ignore: true });
    });

    it('without a lock, keeps the persisted owner when another live process is tracked and drops dead ones', () => {
        const tracked = new Map<number, TrackedSession>([
            [30, { pid: 30, startedBy: 'daemon', happySessionId: 's1' }],
            [31, { pid: 31, startedBy: 'daemon', happySessionId: 's1' }],
        ]);
        mocks.isPidAlive.mockImplementation((pid) => pid === 30);
        const onDead = vi.fn();
        expect(sessionWebhookOwner('s1', 40, tracked, onDead)).toEqual({ ignore: false, liveOwner: null, keepPersistedOwner: true });
        expect(onDead).toHaveBeenCalledWith(31);
    });

    it('adopts a lock owner, reusing what the daemon knew of the session', () => {
        const tracked = new Map<number, TrackedSession>();
        const finished = new Map<string, TrackedSession>([['s1', { pid: 1, startedBy: 'daemon', encryption: { encryptionKey: new Uint8Array(1), encryptionVariant: 'dataKey' } as never }]]);
        const adopted = adoptLiveSessionOwner(tracked, finished, 's1', owner(50));
        expect(adopted).toMatchObject({ startedBy: 'adopted', pid: 50, ownerStartTime: 'start-50', ownerStartedBy: 'daemon' });
        expect(adopted.encryption).toBe(finished.get('s1')!.encryption);
        expect(tracked.get(50)).toBe(adopted);
    });

    it('resolves a reconnect whose child exited because another live owner holds the lock', () => {
        mocks.readLiveSessionOwner.mockReturnValue(owner(60));
        const awaiter = vi.fn();
        const pidToAwaiter = new Map([[61, awaiter]]);
        const onChildExited = vi.fn();
        const tracked = new Map<number, TrackedSession>();
        const handled = adoptOwnerOfExitedReconnectChild({
            exitedPid: 61,
            reconnect: { happySessionId: 's1' },
            pidToAwaiter,
            adopt: (id, o) => adoptLiveSessionOwner(tracked, new Map(), id, o),
            onChildExited,
        });
        expect(handled).toBe(true);
        expect(awaiter).toHaveBeenCalledWith(tracked.get(60));
        expect(onChildExited).toHaveBeenCalledWith(61, { sessionStillRunning: true });
        expect(pidToAwaiter.has(61)).toBe(false);
    });
});
