/**
 * Our additions to upstream's ACP runner (src/agent/acp/runAcp.ts), kept here
 * so upstream merges do not conflict there. runAcp makes one `AcpRunAddons`
 * after it builds the session metadata and calls into it with one line per
 * call site, each marked `// addons`:
 *
 * - OpenCode's auto/ask permission policy, folded into its mode list as
 *   `<agent>:auto` / `<agent>:ask` (src/addons/opencode/acpPermissionModes.ts), with
 *   auto approving each permission request once without asking;
 * - resuming the agent's ACP session (`happy opencode --resume <id>`): the
 *   OpenCode session id recorded in metadata, and a notice when the resume
 *   could not be honoured (src/addons/acp/resume.ts);
 * - `HAPPY_SESSION_ID` for the MCP servers the agent starts (the browser bridge);
 * - finished paragraphs of long streamed text sent while the turn still runs
 *   (src/addons/acp/streamFlush.ts).
 *
 * OpenCode yolo here means OpenCode's own `auto` policy for harness tools; it
 * has nothing to do with the browser yolo toggle.
 */

import type { ApiSessionClient } from '@/api/apiSession';
import type { Metadata } from '@/api/types';
import type { StartSessionResult } from '@/agent/core';
import { mergeAcpSessionConfigIntoMetadata } from '@/agent/acp/sessionConfigMetadata';
import { opencodeModeAgent, opencodeModePolicy, withOpencodePermissionModes, type OpencodePermissionPolicy } from '@/addons/opencode/acpPermissionModes';
import { parseOpencodeMode } from '@/addons/opencode/tui/opencodeSessionConfig';
import type { AcpSessionOpening } from '@/addons/acp/resume';
import type { PermissionResult } from '@/utils/BasePermissionHandler';
import { happySessionEnv } from '@/utils/happySessionEnv';
import { logger } from '@/ui/logger';

/** The runAcp options our additions read; runAcp's own options take them as `& AcpRunAddonOptions`. */
export type AcpRunAddonOptions = {
  /** The agent's ACP session id to continue (`happy opencode --resume <id>`). */
  resumeSessionId?: string;
  /**
   * OpenCode only: `auto` (default) approves permission requests once without
   * asking, like `opencode --auto`; `ask` shows them in the app. Messages from
   * the app can switch it per message through their mode.
   */
  permissionPolicy?: OpencodePermissionPolicy;
};

type SessionConfigSnapshot = Parameters<typeof mergeAcpSessionConfigIntoMetadata>[1];

/** The parts of runAcp's mode state that OpenCode's mode keys are matched against. */
type AcpModeState = {
  modeSelector: { options: Array<{ code: string }>; currentCode: string } | null;
  legacyModes: { availableModes: Array<{ id: string }>; currentModeId: string } | null;
};

/** The permission handler runAcp builds; its `session` follows session swaps (`updateSession`). */
type AcpToolPermissionHandler = {
  handleToolCall(toolCallId: string, toolName: string, input: unknown): Promise<PermissionResult>;
};

type AcpLog = (kind: 'muted' | 'error', message: string) => void;

export class AcpRunAddons {
  private readonly isOpencode: boolean;
  private readonly launchPolicy: OpencodePermissionPolicy;
  private permissionPolicy: OpencodePermissionPolicy;
  private streamFlush: NodeJS.Timeout | null = null;

  /** Logs the way runAcp's own debug lines do, `[<agent>] ...`. */
  readonly log: (message: string) => void;

  constructor(private readonly opts: AcpRunAddonOptions & { agentName: string }, metadata: Metadata) {
    this.isOpencode = metadata.flavor === 'opencode';
    this.launchPolicy = opts.permissionPolicy ?? 'auto';
    this.permissionPolicy = this.launchPolicy;
    this.log = (message) => logger.debug(`[${opts.agentName}] ${message}`);
    if (this.isOpencode && opts.resumeSessionId) {
      metadata.opencodeSessionId = opts.resumeSessionId;
    }
  }

  /** runAcp's metadata merge; OpenCode's mode list is shown as <Agent>-auto / <Agent>-ask. */
  mergeSessionConfig(current: Metadata, snapshot: SessionConfigSnapshot): Metadata {
    const merged = mergeAcpSessionConfigIntoMetadata(current, snapshot);
    return this.isOpencode ? withOpencodePermissionModes(merged, this.permissionPolicy) : merged;
  }

  /**
   * In OpenCode's auto policy, approve each tool request once without asking
   * and record it as approved; otherwise the handler asks the app as before.
   */
  autoApprove(handler: AcpToolPermissionHandler): void {
    const ask = handler.handleToolCall.bind(handler);
    handler.handleToolCall = async (toolCallId, toolName, input) => {
      if (!this.isOpencode || this.permissionPolicy !== 'auto') {
        return ask(toolCallId, toolName, input);
      }
      logger.debug(`[${this.opts.agentName}] Auto-approving tool ${toolName} (${toolCallId})`);
      // The handler's current session, which updateSession swaps after an offline start.
      const session = (handler as unknown as { session: ApiSessionClient }).session;
      session.updateAgentState((currentState) => ({
        ...currentState,
        completedRequests: {
          ...currentState.completedRequests,
          [toolCallId]: {
            tool: toolName,
            arguments: input,
            createdAt: Date.now(),
            completedAt: Date.now(),
            status: 'approved',
            decision: 'approved',
          },
        },
      }));
      return { decision: 'approved' };
    };
  }

  /** AcpBackend options of ours: the session to resume and the agent's extra environment. */
  backendOptions(happySessionId: string | undefined): { resumeSessionId?: string; env: Record<string, string> } {
    return {
      resumeSessionId: this.opts.resumeSessionId,
      // The Happy session id, so MCP servers the agent starts (the browser bridge) know which chat they serve.
      env: happySessionEnv(happySessionId),
    };
  }

  /**
   * Apply a message's permission mode. For OpenCode a mode key picks an agent
   * and/or a permission policy (`build:ask`, `plan`, `bypassPermissions`, ...):
   * the policy applies from this message on, and the agent is switched through
   * ACP as before. Every other agent gets `switchMode` unchanged.
   */
  async switchMode(
    requestedMode: string,
    switchMode: (mode: string) => Promise<void>,
    modeState: () => AcpModeState,
    session: ApiSessionClient,
  ): Promise<void> {
    if (!this.isOpencode) {
      await switchMode(requestedMode);
      return;
    }
    const before = modeState();
    const agentNames = [
      ...(before.modeSelector?.options.map((option) => option.code) ?? []),
      ...(before.legacyModes?.availableModes.map((mode) => mode.id) ?? []),
    ].map(opencodeModeAgent);
    const parsed = parseOpencodeMode(requestedMode, agentNames, this.launchPolicy);
    // Before the agent list is known, `<agent>:<policy>` still sets the policy.
    const policy = parsed.policy ?? opencodeModePolicy(requestedMode) ?? undefined;
    const agent = parsed.agent;
    if (policy && policy !== this.permissionPolicy) {
      logger.debug(`[${this.opts.agentName}] Permission policy: ${policy}`);
      this.permissionPolicy = policy;
    }
    if (agent) {
      await switchMode(agent);
    } else if (!policy) {
      // Not an OpenCode mode key: match it against the agent's modes as before.
      await switchMode(requestedMode);
    }
    const after = modeState();
    const currentModeId = after.modeSelector?.currentCode ?? after.legacyModes?.currentModeId;
    session.updateMetadata((currentMetadata) => this.mergeSessionConfig(currentMetadata, currentModeId ? { currentModeId } : {}));
  }

  /**
   * Forward finished paragraphs of long streamed text while the turn runs,
   * instead of only when the text ends. Stopped by `dispose`.
   */
  startStreamFlush(flush: () => void): void {
    this.streamFlush = setInterval(flush, 1000);
  }

  /** After `backend.startSession()`: record the OpenCode session and say how it was opened. */
  sessionStarted(
    started: StartSessionResult & { acpSessionId?: string; opening?: AcpSessionOpening },
    session: ApiSessionClient,
    log: AcpLog,
  ): void {
    const agentName = this.opts.agentName;
    if (this.isOpencode) {
      // Recorded so the session can be resumed later (app Resume, `happy resume`).
      session.updateMetadata((currentMetadata) => ({
        ...currentMetadata,
        opencodeSessionId: started.acpSessionId,
      }));
    }
    if (started.opening?.kind === 'resumed') {
      log('muted', `Resumed ${agentName} session ${started.acpSessionId} (${started.opening.method})`);
    }
    if (started.opening?.kind === 'resume-failed') {
      const notice = `Could not resume the previous ${agentName} session, so a new one was started and ${agentName} will not remember the earlier conversation. ${started.opening.reason}`;
      log('error', notice);
      session.sendSessionEvent({ type: 'message', message: notice });
    }
  }

  /** On runner shutdown. */
  dispose(): void {
    if (this.streamFlush) {
      clearInterval(this.streamFlush);
      this.streamFlush = null;
    }
  }
}
