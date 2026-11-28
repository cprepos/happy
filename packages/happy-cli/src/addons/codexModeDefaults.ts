/**
 * The mode state a Codex session launches with, kept out of upstream's
 * codex/remoteModeState.ts so upstream merges do not conflict there.
 * remoteModeState re-exports it in one line, so runCodex's import is
 * unchanged.
 *
 * There is no default Codex model on purpose. With nothing picked, the model
 * stays undefined, so thread/start carries `model: null` and turn/start no
 * `model` at all, and Codex runs its own default for the signed-in account.
 * A hard-coded name breaks accounts that do not offer it: a ChatGPT plan
 * rejects GPT-6.1 Sol with `modelNotFound`. A picked model, from `--model` or
 * a message's `meta.model`, is still sent exactly as given. Effort defaults to
 * medium.
 */

import type { PermissionMode } from '@/api/types';
import type { ReasoningEffort } from '@/codex/codexAppServerTypes';
import { CodexRemoteModeState } from '@/codex/remoteModeState';

const DEFAULT_CODEX_EFFORT: ReasoningEffort = 'medium';

export function createCodexRemoteModeState(options: {
    permissionMode: PermissionMode;
    model?: string;
    effort?: ReasoningEffort;
}): CodexRemoteModeState {
    return new CodexRemoteModeState({
        permissionMode: options.permissionMode,
        model: options.model,
        effort: options.effort ?? DEFAULT_CODEX_EFFORT,
    });
}
