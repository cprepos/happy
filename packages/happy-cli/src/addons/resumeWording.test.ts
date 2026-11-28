import { describe, expect, it } from 'vitest';
import { tmpdir } from 'os';
import { join } from 'path';
import { resumeFolderMissing, webhookTimeoutMessage } from './resumeWording';

describe('resume wording', () => {
  it('names the pid in the webhook timeout message', () => {
    expect(webhookTimeoutMessage(42)).toContain('(PID 42)');
  });

  it('returns null for an existing folder and a readable error for a missing one', async () => {
    expect(await resumeFolderMissing(tmpdir())).toBeNull();
    const gone = join(tmpdir(), `resume-wording-missing-${process.pid}-${Date.now()}`);
    expect(await resumeFolderMissing(gone)).toEqual({
      type: 'error',
      errorMessage: `The folder ${gone} is no longer on this computer, so this session cannot be resumed there.`,
    });
  });
});
