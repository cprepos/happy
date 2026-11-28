import { describe, expect, it } from 'vitest';
import type { SessionConfigOption } from '@agentclientprotocol/sdk';
import { acpConfigOptionFor } from './acpConfigSelector';

// The order and shape `opencode acp` 1.19 returns from session/new.
const OPENCODE_CONFIG_OPTIONS = [
  {
    id: 'model',
    name: 'Model',
    category: 'model',
    type: 'select',
    currentValue: 'coder/coder',
    options: [{ value: 'coder/coder', name: 'Coder/Qwen' }, { value: 'opencode/big-pickle', name: 'OpenCode Zen/Big Pickle' }],
  },
  {
    id: 'mode',
    name: 'Session Mode',
    category: 'mode',
    type: 'select',
    currentValue: 'build',
    options: [{ value: 'build', name: 'build' }, { value: 'plan', name: 'plan' }],
  },
] as unknown as SessionConfigOption[];

describe('acpConfigOptionFor', () => {
  it('does not mistake a model option listed first for the mode selector', () => {
    expect(acpConfigOptionFor(OPENCODE_CONFIG_OPTIONS, 'mode')).toEqual([OPENCODE_CONFIG_OPTIONS[1]]);
    expect(acpConfigOptionFor(OPENCODE_CONFIG_OPTIONS, 'model').map((option) => option.id)).toEqual(['model']);
  });

  it('falls back to id heuristics when no category is declared', () => {
    const uncategorized = OPENCODE_CONFIG_OPTIONS.map(({ category: _category, ...rest }) => rest) as unknown as SessionConfigOption[];
    expect(acpConfigOptionFor(uncategorized, 'mode').map((option) => option.id)).toEqual(['mode']);
    expect(acpConfigOptionFor(uncategorized, 'model').map((option) => option.id)).toEqual(['model']);
  });

  it('answers nothing when no select option controls the category', () => {
    expect(acpConfigOptionFor([], 'mode')).toEqual([]);
  });
});
