/**
 * Our additions to upstream's AgyBackend (src/agy/AgyBackend.ts), kept here so
 * upstream merges do not conflict there. AgyBackend calls in with one line
 * each, marked `// addons`:
 *
 * - `AgyBackendAddonOptions`: the conversation to continue from the first
 *   turn (`happy agy --resume <id>`), a callback once the conversation is
 *   pinned (recorded as agyConversationId so the session can be resumed), and
 *   extra environment for each turn (the session id for MCP servers agy starts);
 * - `agyTurnEnv`: each turn's environment, without the session-scoped launch
 *   values, plus that extra environment;
 * - `watchAgyLogin`: stops a turn at once when agy is not signed in, instead of
 *   letting it wait a minute for an OAuth code nobody can type, and fails the
 *   turn with a sign-in hint rather than the OAuth URL.
 */

import type { ChildProcess } from 'node:child_process';
import type { AgentMessage } from '@/agent/core/AgentBackend';
import { sanitizeSessionEnvironment } from '@/daemon/sessionEnvironment';

export interface AgyBackendAddonOptions {
  /** agy conversation to continue from the first turn (`happy agy --resume <id>`). */
  conversationId?: string | null;
  /** Called once the backend knows which agy conversation this session uses. */
  onConversationId?: (conversationId: string) => void;
  /** Added to each turn's agy environment (the session id, for the MCP servers agy starts). */
  env?: Record<string, string>;
}

/** Each turn's agy environment. */
export function agyTurnEnv(options: AgyBackendAddonOptions): NodeJS.ProcessEnv {
  return { ...sanitizeSessionEnvironment(process.env), ...options.env };
}

/**
 * What an unauthenticated agy prints to stderr in print mode. It then waits 60s
 * for an OAuth code on stdin, which a headless turn can never supply.
 */
const AGY_AUTH_REQUIRED_PATTERN = /Authentication required\. Please visit the URL to log in|You are not logged into Antigravity/;

/** Error shown instead of the OAuth URL when agy has no stored login. */
export const AGY_LOGIN_REQUIRED_DETAIL =
  'Antigravity is not signed in on this machine. Run `agy` once in a terminal on this machine and complete the Google sign-in, then send the message again.';

/** How much stderr to keep when looking for the sign-in prompt. */
const AGY_AUTH_TAIL_CHARS = 4_000;

export type AgyLoginWatch = {
  /**
   * On the turn's close: when agy asked for a sign-in, fail the turn with the
   * hint and answer true, so the caller stops there.
   */
  failTurn(emit: (message: AgentMessage) => void, reject: (error: Error) => void): boolean;
};

/** Watch a turn's stderr for agy's sign-in prompt and stop the turn when it appears. */
export function watchAgyLogin(child: ChildProcess, log: (msg: string) => void): AgyLoginWatch {
  let tail = '';
  let required = false;
  child.stderr?.on('data', (chunk: string) => {
    if (required) {
      return;
    }
    tail = `${tail}${chunk}`.slice(-AGY_AUTH_TAIL_CHARS);
    if (AGY_AUTH_REQUIRED_PATTERN.test(tail)) {
      required = true;
      log('agy is not signed in; stopping the turn');
      child.kill('SIGTERM');
    }
  });
  return {
    failTurn(emit, reject) {
      if (!required) {
        return false;
      }
      emit({ type: 'status', status: 'error', detail: AGY_LOGIN_REQUIRED_DETAIL });
      reject(new Error(AGY_LOGIN_REQUIRED_DETAIL));
      return true;
    },
  };
}
