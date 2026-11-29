import { mkdirSync, mkdtempSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import type { ApiSessionClient } from '@/api/apiSession';
import type { Metadata } from '@/api/types';
import { localAgentInstanceId, withAgentInstanceId } from './agentInstance';
import { reopenReconnectedSession } from './session/reopenSession';

const { mockConfiguration } = vi.hoisted(() => ({ mockConfiguration: { happyHomeDir: '' } }));
vi.mock('@/configuration', () => ({ configuration: mockConfiguration }));

const ID = 'xu3gmj87p4goav2ubm6sw1m2';
const OTHER_ID = 'piilbuj77abcdefghijklmno';
const META = { path: '/x', host: 'prep-ml' } as Metadata;

describe('localAgentInstanceId', () => {
  let root: string;
  let home: string;
  const write = (contents: string) => {
    mkdirSync(join(home, 'agent'), { recursive: true });
    writeFileSync(join(home, 'agent', 'instance-id'), contents);
  };

  beforeEach(() => {
    root = mkdtempSync(join(tmpdir(), 'agent-instance-'));
    home = join(root, 'happy');
    mkdirSync(home);
  });
  afterEach(() => rmSync(root, { recursive: true, force: true }));

  it('reads a valid id, trimmed of its newline', () => {
    write(`${ID}\n`);
    expect(localAgentInstanceId(home)).toBe(ID);
  });

  it('leaves out a missing, empty or malformed id', () => {
    expect(localAgentInstanceId(home)).toBeUndefined();
    write('');
    expect(localAgentInstanceId(home)).toBeUndefined();
    write('\n');
    expect(localAgentInstanceId(home)).toBeUndefined();
    write(ID.slice(1));
    expect(localAgentInstanceId(home)).toBeUndefined();
    write(`${ID}a`);
    expect(localAgentInstanceId(home)).toBeUndefined();
    write(ID.toUpperCase());
    expect(localAgentInstanceId(home)).toBeUndefined();
    write(`1${ID.slice(1)}`);
    expect(localAgentInstanceId(home)).toBeUndefined();
  });

  it('reads through a symlinked home dir', () => {
    write(`${ID}\n`);
    const link = join(root, 'agent-home');
    symlinkSync(home, link);
    expect(localAgentInstanceId(link)).toBe(ID);
  });
});

describe('withAgentInstanceId', () => {
  let home: string;
  const writeLocalId = () => {
    mkdirSync(join(home, 'agent'), { recursive: true });
    writeFileSync(join(home, 'agent', 'instance-id'), `${ID}\n`);
  };

  beforeEach(() => {
    home = mkdtempSync(join(tmpdir(), 'agent-instance-'));
    mockConfiguration.happyHomeDir = home;
  });
  afterEach(() => rmSync(home, { recursive: true, force: true }));

  it('keeps an id the metadata already has', () => {
    writeLocalId();
    const meta = { ...META, agentInstanceId: OTHER_ID };
    expect(withAgentInstanceId(meta)).toBe(meta);
  });

  it('adds the local id when the metadata has none', () => {
    writeLocalId();
    expect(withAgentInstanceId(META)).toEqual({ ...META, agentInstanceId: ID });
  });

  it('sets nothing when there is no local id', () => {
    const result = withAgentInstanceId(META);
    expect(result).toEqual(META);
    expect(Object.keys(result)).not.toContain('agentInstanceId');
  });

  describe('in the reconnect metadata of reopenReconnectedSession', () => {
    const reopen = (): ((metadata: Metadata) => Metadata) => {
      let handler: ((metadata: Metadata) => Metadata) | undefined;
      const session = {
        suppressNextArchiveSignal: vi.fn(),
        skipExistingMessages: vi.fn(),
        updateMetadata: vi.fn((h: (metadata: Metadata) => Metadata) => { handler = h; }),
      } as unknown as ApiSessionClient;
      reopenReconnectedSession(session, { sessionId: 'sess-1' } as never);
      expect(handler).toBeDefined();
      return handler!;
    };

    it('backfills the id, also on a server copy after a version mismatch', () => {
      writeLocalId();
      const handler = reopen();
      expect(handler({ ...META, lifecycleState: 'archived' })).toMatchObject({ lifecycleState: 'running', agentInstanceId: ID });
    });

    it('keeps the id a reconnected session already carries', () => {
      writeLocalId();
      expect(reopen()({ ...META, agentInstanceId: OTHER_ID }).agentInstanceId).toBe(OTHER_ID);
    });
  });
});
