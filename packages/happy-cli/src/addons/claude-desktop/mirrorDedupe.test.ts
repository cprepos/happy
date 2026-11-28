/**
 * The desktop app mirror's duplicate-id skipping, end to end through the real
 * session client: two clients stand in for two `happy attach` processes on one
 * desktop chat, posting to a fake server that keeps one message per localId
 * (as happy-server and happy-server-rs do).
 */

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

import { ApiSessionClient } from '@/api/apiSession';
import { decodeBase64, decrypt } from '@/api/encryption';
import type { RawJSONLines } from '@/claude/types';
import { createDesktopMirrorDedupe, desktopMirrorMessage, turnIdFor } from './mirrorDedupe';

const { mockIo, mockAxiosPost, testHome } = vi.hoisted(() => ({
    mockIo: vi.fn(),
    mockAxiosPost: vi.fn(),
    testHome: { dir: '' },
}));

vi.mock('socket.io-client', () => ({ io: mockIo }));
vi.mock('axios', () => ({ default: { get: vi.fn(), post: mockAxiosPost, put: vi.fn() } }));
vi.mock('@/configuration', () => ({
    configuration: {
        serverUrl: 'https://server.test',
        get happyHomeDir() {
            return testHome.dir;
        },
    },
}));
vi.mock('@/ui/logger', () => ({ logger: { debug: vi.fn(), debugLargeJson: vi.fn(), warn: vi.fn() } }));
vi.mock('@/api/rpc/RpcHandlerManager', () => ({
    RpcHandlerManager: class {
        onSocketConnect = vi.fn();
        onSocketDisconnect = vi.fn();
        handleRequest = vi.fn(async () => '');
    },
}));
vi.mock('@/modules/common/registerCommonHandlers', () => ({ registerCommonHandlers: vi.fn() }));
vi.mock('@/utils/lidState', () => ({
    shouldReconnect: () => false,
    retainReconnectCapabilityMonitor: vi.fn(),
    releaseReconnectCapabilityMonitor: vi.fn(),
}));

const session = {
    id: 'desktop-session',
    seq: 0,
    metadata: {
        path: '/tmp',
        host: 'localhost',
        homeDir: '/home/user',
        happyHomeDir: '/home/user/.happy',
        happyLibDir: '/home/user/.happy/lib',
        happyToolsDir: '/home/user/.happy/tools',
    },
    metadataVersion: 0,
    agentState: null,
    agentStateVersion: 0,
    encryptionKey: new Uint8Array(32),
    encryptionVariant: 'legacy' as const,
};

/** The server's messages for the session, keyed by localId: a repeated localId creates nothing. */
let server: Map<string, string>;

function userEntry(uuid: string, text: string): RawJSONLines {
    return { type: 'user', uuid, isSidechain: false, message: { role: 'user', content: text } } as unknown as RawJSONLines;
}

function assistantEntry(uuid: string, text: string): RawJSONLines {
    return {
        type: 'assistant',
        uuid,
        isSidechain: false,
        message: { role: 'assistant', model: 'test', content: [{ type: 'text', text }] },
    } as unknown as RawJSONLines;
}

/** One `happy attach` process: its own session client and its own dedupe. */
function attachProcess() {
    const client = new ApiSessionClient('fake-token', session);
    const dedupe = createDesktopMirrorDedupe();
    return {
        client,
        forward: (entry: RawJSONLines) => dedupe.forward(entry, () => client.sendClaudeSessionMessageFromLocalTranscript(entry)),
        flush: () => (client as unknown as { flushOutbox(): Promise<void> }).flushOutbox(),
    };
}

function serverEnvelopes(): Array<{ turn?: string; ev: { t: string; text?: string } }> {
    return [...server.values()].map((c) => (decrypt(session.encryptionKey, session.encryptionVariant, decodeBase64(c)) as { content: never }).content);
}

describe('desktop app mirror duplicate ids', () => {
    beforeEach(() => {
        vi.clearAllMocks();
        server = new Map();
        testHome.dir = mkdtempSync(join(tmpdir(), 'mirror-dedupe-'));
        mockIo.mockReturnValue({
            connected: false,
            connect: vi.fn(),
            on: vi.fn(),
            off: vi.fn(),
            emit: vi.fn(),
            emitWithAck: vi.fn(async () => ({ result: 'error' })),
            volatile: { emit: vi.fn() },
            close: vi.fn(),
        });
        mockAxiosPost.mockImplementation(async (_url: string, body: { messages: Array<{ localId: string; content: string }> }) => {
            for (const message of body.messages) {
                if (!server.has(message.localId)) server.set(message.localId, message.content);
            }
            return { data: { messages: [] } };
        });
    });

    afterEach(() => {
        rmSync(testHome.dir, { recursive: true, force: true });
    });

    it('two processes forwarding the same entries leave one copy of each message', async () => {
        const entries = [userEntry('u-1', 'hello'), assistantEntry('a-1', 'hi there')];

        const single = attachProcess();
        for (const entry of entries) await single.forward(entry);
        await single.flush();
        const once = serverEnvelopes();
        expect(once.length).toBeGreaterThan(0);

        server = new Map();
        const first = attachProcess();
        const second = attachProcess();
        for (const entry of entries) {
            await first.forward(entry);
            await second.forward(entry);
        }
        await second.flush();
        await first.flush();

        const twice = serverEnvelopes();
        expect(twice.map((e) => e.ev)).toEqual(once.map((e) => e.ev));
        expect(twice.filter((e) => e.ev.t === 'text').map((e) => e.ev.text)).toEqual(['hello', 'hi there']);
        // Both processes named the turn the same way, so no copy is left on a stray turn.
        const turns = new Set(twice.map((e) => e.turn).filter(Boolean));
        expect(turns).toEqual(new Set([turnIdFor('a-1')]));
    });

    it('lets different entries through', async () => {
        const mirror = attachProcess();
        await mirror.forward(assistantEntry('a-1', 'one'));
        await mirror.forward(assistantEntry('a-2', 'two'));
        await mirror.flush();
        expect(serverEnvelopes().filter((e) => e.ev.t === 'text').map((e) => e.ev.text)).toEqual(['one', 'two']);
    });

    it('does not send an entry this process already forwarded', async () => {
        const mirror = attachProcess();
        const entry = assistantEntry('a-1', 'once');
        expect(await mirror.forward(entry)).toBe(true);
        expect(await mirror.forward({ ...entry } as RawJSONLines)).toBe(false);
        await mirror.flush();
        expect(serverEnvelopes().filter((e) => e.ev.t === 'text').map((e) => e.ev.text)).toEqual(['once']);
        expect(mockAxiosPost.mock.calls.flatMap((call) => call[1].messages).length).toBe(server.size);
    });

    it('leaves messages sent outside a mirror forward alone', () => {
        expect(desktopMirrorMessage({ role: 'session', content: { turn: 't', ev: { t: 'text', text: 'x' } } })).toBeUndefined();
    });
});
