/**
 * Our fix to how runAcp finds an agent's mode and model selectors, kept out
 * of upstream's runAcp.ts so upstream merges do not conflict there. Upstream's
 * `extractConfigSelector` takes the first select option that matches the
 * category, by declared category or else by id/name; OpenCode lists its
 * `model` option before `mode`, and "model" contains "mode", so the model
 * list was taken for the mode list. runAcp hands upstream's function only the
 * option this picks:
 *
 *   modeSelector = extractConfigSelector(acpConfigOptionFor(configOptions, 'mode'), 'mode'); // addons
 *
 * An option whose declared category matches always wins. Only when no option
 * declares the category do the id/name heuristics apply, and the mode
 * heuristic skips anything that looks like a model.
 */

import type { SessionConfigOption } from '@agentclientprotocol/sdk';

function normalizeComparable(value: string): string {
  return value.trim().toLowerCase();
}

/** The one select option that controls `category`, as a list (empty when there is none). */
export function acpConfigOptionFor(
  configOptions: SessionConfigOption[],
  category: 'mode' | 'model',
): SessionConfigOption[] {
  const looksLikeCategory = (option: SessionConfigOption): boolean => {
    const id = normalizeComparable(option.id);
    const name = normalizeComparable(option.name);
    const looksLikeModel = id.includes('model') || name.includes('model');
    if (category === 'model') {
      return looksLikeModel;
    }
    return !looksLikeModel
      && (id.includes('mode') || id.includes('permission') || name.includes('mode') || name.includes('permission'));
  };

  const selects = configOptions.filter((option) => option.type === 'select');
  const option = selects.find((candidate) => candidate.category === category)
    ?? selects.find(looksLikeCategory);
  return option ? [option] : [];
}
