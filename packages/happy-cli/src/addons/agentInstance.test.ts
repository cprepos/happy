import { mkdirSync, mkdtempSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { localAgentInstanceId } from './agentInstance';

const ID = 'xu3gmj87p4goav2ubm6sw1m2';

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
