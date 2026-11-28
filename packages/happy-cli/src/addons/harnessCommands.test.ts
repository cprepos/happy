import { describe, expect, it } from 'vitest';
import { agyResumeConversationId, harnessUsage } from './harnessCommands';

describe('agyResumeConversationId', () => {
  it('reads the id after --resume', () => {
    expect(agyResumeConversationId(['agy', '--model', 'x', '--resume', 'conv-1'])).toBe('conv-1');
  });

  it('is undefined without --resume', () => {
    expect(agyResumeConversationId(['agy', '--verbose'])).toBeUndefined();
  });

  it('takes the last --resume, as the flag loop did', () => {
    expect(agyResumeConversationId(['agy', '--resume', 'a', '--resume', 'b'])).toBe('b');
  });

  it('throws when --resume has no id', () => {
    expect(() => agyResumeConversationId(['agy', '--resume'])).toThrow('happy agy --resume needs an agy conversation id');
  });
});

describe('harnessUsage', () => {
  it('lists the agy and OpenCode lines', () => {
    expect(harnessUsage.split('\n')[0]).toContain('happy agy --resume <id>');
    expect(harnessUsage).toContain('happy opencode --acp');
  });
});
