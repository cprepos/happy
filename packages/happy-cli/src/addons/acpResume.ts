/**
 * Resuming an agent's ACP session (`happy opencode --resume <id>`), kept out
 * of upstream's AcpBackend.ts so upstream merges do not conflict there.
 * AcpBackend calls in with one line each:
 *
 * - `startSession` asks `resumeAcpSession` before it creates a session, and
 *   uses the session it answers instead of `session/new` when there is one;
 * - `handleSessionUpdate` drops what `droppingReplayedUpdate` says to drop
 *   while `session/load` streams the old conversation back;
 * - its result carries `acpSessionId` and `opening` (AcpStartSessionResult).
 */

import type {
  ClientSideConnection,
  InitializeResponse,
  NewSessionRequest,
  NewSessionResponse,
} from '@agentclientprotocol/sdk';
import type { StartSessionResult } from '@/agent/core';
import { logger } from '@/ui/logger';

/**
 * How `startSession` opened the agent's session.
 *
 * - `new`: a fresh `session/new` (no resume was asked for).
 * - `resumed`: the requested session continues, via `method`.
 * - `resume-failed`: a resume was asked for but could not be honoured, so a
 *   fresh session was started instead; `reason` says why.
 */
export type AcpSessionOpening =
  | { kind: 'new' }
  | { kind: 'resumed'; method: 'session/resume' | 'session/load' }
  | { kind: 'resume-failed'; reason: string };

/** `startSession` result with the agent's own ACP session id. */
export interface AcpStartSessionResult extends StartSessionResult {
  /** The agent's ACP session id (the one to pass back as `resumeSessionId`). */
  acpSessionId: string;
  opening: AcpSessionOpening;
}

/**
 * Pick the ACP method that continues an existing session, or null when the
 * agent advertises none. `session/resume` wins because it does not stream the
 * old conversation back; `session/load` does, and that replay must be dropped.
 */
export function selectAcpResumeMethod(
  capabilities: InitializeResponse['agentCapabilities'],
): 'session/resume' | 'session/load' | null {
  if (capabilities?.sessionCapabilities?.resume) {
    return 'session/resume';
  }
  if (capabilities?.loadSession) {
    return 'session/load';
  }
  return null;
}

/** Backends whose `session/load` is streaming the old conversation back. */
const replaying = new WeakSet<object>();

/**
 * True for an update to drop: while `session/load` streams the whole
 * conversation back before it answers, keep what describes the session
 * (commands, config, mode) and drop the transcript, which the Happy session
 * already holds.
 */
export function droppingReplayedUpdate(backend: object, updateType: string | undefined): boolean {
  if (!replaying.has(backend)
    || updateType === 'available_commands_update'
    || updateType === 'config_option_update'
    || updateType === 'config_options_update'
    || updateType === 'current_mode_update') {
    return false;
  }
  logger.debug(`[AcpBackend] Dropping replayed ${updateType ?? 'unknown'} update from session/load`);
  return true;
}

export type AcpResumeRequest = {
  /** The AcpBackend asking; keyed for the replay filter. */
  backend: object;
  connection: ClientSideConnection;
  /** ACP session id to continue; nothing is resumed without one. */
  resumeSessionId?: string;
  agentName: string;
  /** The transport's agent name, used in timeout messages as upstream's are. */
  transportName: string;
  capabilities: InitializeResponse['agentCapabilities'];
  cwd: string;
  mcpServers: NewSessionRequest['mcpServers'];
  /** Rejects when the agent process fails to start. */
  startupFailurePromise: Promise<never>;
  /** True for the startup failure itself, which is rethrown instead of reported. */
  isStartupFailure: (error: unknown) => boolean;
  timeoutMs: number;
};

export type AcpResumeOutcome = {
  opening: AcpSessionOpening;
  /**
   * The resumed session, shaped as `session/new` answers (with the resumed
   * id as `sessionId`), so AcpBackend continues exactly as after a new
   * session; null when a new session must be created.
   */
  response: NewSessionResponse | null;
};

/**
 * Continue the requested session when the agent can; otherwise answer that a
 * new one is needed and, when a resume was asked for, why.
 */
export async function resumeAcpSession(request: AcpResumeRequest): Promise<AcpResumeOutcome> {
  const { resumeSessionId } = request;
  if (!resumeSessionId) {
    return { opening: { kind: 'new' }, response: null };
  }
  const method = selectAcpResumeMethod(request.capabilities);
  let opening: AcpSessionOpening;
  let response: NewSessionResponse | null = null;
  if (!method) {
    opening = {
      kind: 'resume-failed',
      reason: `${request.agentName} does not support resuming ACP sessions (no loadSession or session.resume capability)`,
    };
  } else {
    let timeoutHandle: NodeJS.Timeout | null = null;
    try {
      logger.debug(`[AcpBackend] Resuming session ${resumeSessionId} via ${method}`);
      if (method === 'session/load') {
        replaying.add(request.backend);
      }
      const params = { sessionId: resumeSessionId, cwd: request.cwd, mcpServers: request.mcpServers };
      const opened = method === 'session/resume'
        ? request.connection.resumeSession(params)
        : request.connection.loadSession(params);
      const answered = await Promise.race([
        request.startupFailurePromise,
        opened,
        new Promise<never>((_, reject) => {
          timeoutHandle = setTimeout(() => {
            reject(new Error(`${method} timeout after ${request.timeoutMs}ms - ${request.transportName} did not respond`));
          }, request.timeoutMs);
        }),
      ]);
      response = { ...answered, sessionId: resumeSessionId } as NewSessionResponse;
      opening = { kind: 'resumed', method };
      logger.debug(`[AcpBackend] Session resumed: ${resumeSessionId} (${method})`);
    } catch (error) {
      if (request.isStartupFailure(error)) {
        throw error;
      }
      const detail = error instanceof Error ? error.message : JSON.stringify(error);
      opening = { kind: 'resume-failed', reason: `${method} for ${resumeSessionId} failed: ${detail}` };
    } finally {
      replaying.delete(request.backend);
      if (timeoutHandle) {
        clearTimeout(timeoutHandle);
      }
    }
  }
  if (opening.kind === 'resume-failed') {
    logger.debug(`[AcpBackend] ${opening.reason}; starting a new session`);
  }
  return { opening, response };
}
