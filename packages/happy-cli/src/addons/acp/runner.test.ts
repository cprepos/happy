/**
 * Our runAcp additions (src/addons/acp/runner.ts) exercised through upstream's
 * runner: OpenCode's auto/ask permission policy, resuming an OpenCode session,
 * and resume-in-place of a Happy session. Same mocks as upstream's
 * src/agent/acp/runAcp.test.ts.
 */
import { beforeEach, describe, expect, it, vi } from 'vitest';

const mocks = vi.hoisted(() => {
  const sessionHandlers = new Map<string, (params: any) => Promise<any> | any>();
  let userMessageHandler: ((message: any) => void) | null = null;
  let killHandler: (() => Promise<void>) | null = null;

  const mockSession = {
    onUserMessage: vi.fn((handler: (message: any) => void) => {
      userMessageHandler = handler;
    }),
    keepAlive: vi.fn(),
    sendSessionProtocolMessage: vi.fn(),
    sendSessionEvent: vi.fn(),
    updateMetadata: vi.fn(),
    suppressNextArchiveSignal: vi.fn(),
    skipExistingMessages: vi.fn(),
    sendSessionDeath: vi.fn(),
    flush: vi.fn(async () => {}),
    close: vi.fn(async () => {}),
    updateAgentState: vi.fn((handler: (state: Record<string, unknown>) => Record<string, unknown>) => {
      handler({});
    }),
    rpcHandlerManager: {
      registerHandler: vi.fn((name: string, handler: (params: any) => Promise<any> | any) => {
        sessionHandlers.set(name, handler);
      }),
    },
  };

  const backendState = {
    listeners: [] as Array<(message: any) => void>,
    prompts: [] as Array<{ sessionId: string; prompt: string }>,
    setConfigOptionCalls: [] as Array<{ configId: string; value: string }>,
    setModeCalls: [] as string[],
    setModelCalls: [] as string[],
    startSessionMessages: [] as any[],
    sendPromptError: null as Error | null,
    startSessionCalls: 0,
    cancelCalls: [] as string[],
    disposeCalls: 0,
    constructorArgs: null as any,
    opening: { kind: 'new' } as any,
  };

  return {
    mockReadSettings: vi.fn(async () => ({ machineId: 'machine-1', sandboxConfig: undefined })),
    mockApiCreate: vi.fn(),
    mockGetOrCreateMachine: vi.fn(async () => ({})),
    mockGetOrCreateSession: vi.fn(async () => ({ id: 'session-1' })),
    mockSetupOfflineReconnection: vi.fn(),
    mockNotifyDaemonSessionStarted: vi.fn(async () => ({ error: null })),
    mockStartHappyServer: vi.fn(),
    mockProjectPath: vi.fn(() => '/tmp/happy'),
    mockSetBackend: vi.fn(),
    mockKillRegister: vi.fn((_rpc: unknown, handler: () => Promise<void>) => {
      killHandler = handler;
    }),
    mockLoggerDebug: vi.fn(),
    mockConsoleLog: vi.spyOn(console, 'log').mockImplementation(() => {}),
    sessionHandlers,
    getUserMessageHandler: () => userMessageHandler,
    setUserMessageHandler: (handler: ((message: any) => void) | null) => {
      userMessageHandler = handler;
    },
    getKillHandler: () => killHandler,
    setKillHandler: (handler: (() => Promise<void>) | null) => {
      killHandler = handler;
    },
    mockSession,
    backendState,
  };
});

vi.mock('@/persistence', async () => {
  const actual = await vi.importActual<typeof import('@/persistence')>('@/persistence');
  return {
    ...actual,
    readSettings: mocks.mockReadSettings,
  };
});

vi.mock('@/api/api', () => ({
  ApiClient: {
    create: mocks.mockApiCreate,
  },
}));

vi.mock('@/daemon/run', () => ({
  initialMachineMetadata: { host: 'host', platform: 'darwin', happyCliVersion: 'test', homeDir: '/tmp', happyHomeDir: '/tmp/.happy', happyLibDir: '/tmp/happy' },
}));

vi.mock('@/utils/setupOfflineReconnection', () => ({
  setupOfflineReconnection: mocks.mockSetupOfflineReconnection,
}));

vi.mock('@/daemon/controlClient', () => ({
  notifyDaemonSessionStarted: mocks.mockNotifyDaemonSessionStarted,
}));

vi.mock('@/claude/registerKillSessionHandler', () => ({
  registerKillSessionHandler: mocks.mockKillRegister,
}));

vi.mock('@/claude/utils/startHappyServer', () => ({
  startHappyServer: mocks.mockStartHappyServer,
}));

vi.mock('@/projectPath', () => ({
  projectPath: mocks.mockProjectPath,
}));

vi.mock('@/utils/serverConnectionErrors', () => ({
  connectionState: {
    setBackend: mocks.mockSetBackend,
  },
}));

vi.mock('@/ui/logger', () => ({
  logger: {
    debug: mocks.mockLoggerDebug,
  },
}));

vi.mock('@/agent/acp/AcpBackend', () => ({
  AcpBackend: class MockAcpBackend {
    constructor(args: any) {
      mocks.backendState.constructorArgs = args;
    }

    onMessage(handler: (message: any) => void) {
      mocks.backendState.listeners.push(handler);
    }

    offMessage(handler: (message: any) => void) {
      mocks.backendState.listeners = mocks.backendState.listeners.filter((item) => item !== handler);
    }

    async startSession() {
      mocks.backendState.startSessionCalls += 1;
      for (const message of mocks.backendState.startSessionMessages) {
        for (const listener of mocks.backendState.listeners) {
          listener(message);
        }
      }
      return { sessionId: 'acp-session-1', acpSessionId: 'ses_agent_1', opening: mocks.backendState.opening };
    }

    async sendPrompt(sessionId: string, prompt: string) {
      mocks.backendState.prompts.push({ sessionId, prompt });
      if (mocks.backendState.sendPromptError) {
        throw mocks.backendState.sendPromptError;
      }
      for (const listener of mocks.backendState.listeners) {
        listener({ type: 'status', status: 'running' });
        listener({ type: 'model-output', textDelta: 'hello' });
        listener({ type: 'tool-call', toolName: 'ReadFile', args: { path: 'README.md' }, callId: 'tool-1' });
        listener({ type: 'tool-result', toolName: 'ReadFile', result: { ok: true }, callId: 'tool-1' });
        listener({ type: 'status', status: 'idle' });
      }
    }

    async setSessionConfigOption(configId: string, value: string) {
      mocks.backendState.setConfigOptionCalls.push({ configId, value });
      return true;
    }

    async setSessionMode(modeId: string) {
      mocks.backendState.setModeCalls.push(modeId);
      return true;
    }

    async setSessionModel(modelId: string) {
      mocks.backendState.setModelCalls.push(modelId);
      return true;
    }

    async cancel(sessionId: string) {
      mocks.backendState.cancelCalls.push(sessionId);
      for (const listener of mocks.backendState.listeners) {
        listener({ type: 'status', status: 'stopped' });
      }
    }

    async dispose() {
      mocks.backendState.disposeCalls += 1;
    }
  },
}));

import { runAcp } from '@/agent/acp/runAcp';
import { SESSION_SCOPED_ENV_KEYS } from '@/daemon/sessionEnvironment';

describe('runAcp addons', () => {
  const stripAnsi = (line: string) => line.replace(/\u001b\[[0-9;]*m/g, '');
  const stripLogPrefix = (line: string) => stripAnsi(line).replace(/^\[\d{2}:\d{2}\] /, '');
  const consoleLines = () => mocks.mockConsoleLog.mock.calls
    .map((args) => args.map((arg) => String(arg)).join(' '))
    .map(stripLogPrefix);

  beforeEach(() => {
    vi.clearAllMocks();
    // A test run started from inside a live session must not reconnect to it.
    for (const key of SESSION_SCOPED_ENV_KEYS) {
      delete process.env[key];
    }
    mocks.sessionHandlers.clear();
    mocks.setUserMessageHandler(null);
    mocks.setKillHandler(null);
    mocks.backendState.listeners = [];
    mocks.backendState.prompts = [];
    mocks.backendState.setConfigOptionCalls = [];
    mocks.backendState.setModeCalls = [];
    mocks.backendState.setModelCalls = [];
    mocks.backendState.startSessionMessages = [];
    mocks.backendState.sendPromptError = null;
    mocks.backendState.startSessionCalls = 0;
    mocks.backendState.cancelCalls = [];
    mocks.backendState.disposeCalls = 0;
    mocks.backendState.constructorArgs = null;
    mocks.backendState.opening = { kind: 'new' };

    mocks.mockApiCreate.mockResolvedValue({
      getOrCreateMachine: mocks.mockGetOrCreateMachine,
      getOrCreateSession: mocks.mockGetOrCreateSession,
    });
    mocks.mockSetupOfflineReconnection.mockImplementation(() => ({
      session: mocks.mockSession,
      reconnectionHandle: { cancel: vi.fn() },
      isOffline: false,
    }));
    mocks.mockStartHappyServer.mockResolvedValue({
      url: 'http://127.0.0.1:9876',
      stop: vi.fn(),
    });
  });

  describe('OpenCode permission policy', () => {
    const credentials = { token: 'token', encryption: { type: 'legacy' as const, secret: new Uint8Array(32) } };
    const metadataAfterUpdates = () => mocks.mockSession.updateMetadata.mock.calls
      .reduce((current: Record<string, unknown>, [update]) => update(current), {});
    const opencodeModes = {
      type: 'event',
      name: 'config_options_update',
      payload: {
        configOptions: [
          {
            type: 'select',
            id: 'mode',
            name: 'Mode',
            category: 'mode',
            currentValue: 'build',
            options: [
              { value: 'build', name: 'build' },
              { value: 'plan', name: 'plan' },
            ],
          },
        ],
      },
    };

    async function start(permissionPolicy?: 'auto' | 'ask') {
      mocks.backendState.startSessionMessages = [opencodeModes];
      const runPromise = runAcp({ credentials, agentName: 'opencode', command: 'opencode', args: ['acp'], permissionPolicy });
      await vi.waitFor(() => {
        expect(mocks.backendState.startSessionCalls).toBe(1);
        expect(mocks.getUserMessageHandler()).toBeTypeOf('function');
      });
      return { runPromise };
    }

    async function stop(runPromise: Promise<void>) {
      await mocks.getKillHandler()!();
      await runPromise;
    }

    function send(text: string, permissionMode?: string) {
      mocks.getUserMessageHandler()!({
        role: 'user',
        content: { type: 'text', text },
        meta: permissionMode ? { permissionMode } : {},
      });
    }

    it('starts in auto mode, lists auto and ask per agent and approves requests itself', async () => {
      const { runPromise } = await start();
      expect(metadataAfterUpdates()).toMatchObject({
        currentOperatingModeCode: 'build:auto',
        operatingModes: [
          expect.objectContaining({ code: 'build:auto', value: 'Build-auto' }),
          expect.objectContaining({ code: 'build:ask', value: 'Build-ask' }),
          expect.objectContaining({ code: 'plan:auto', value: 'Plan-auto' }),
          expect.objectContaining({ code: 'plan:ask', value: 'Plan-ask' }),
        ],
      });
      const handler = mocks.backendState.constructorArgs.permissionHandler;
      await expect(handler.handleToolCall('call-1', 'bash', { command: 'ls' })).resolves.toEqual({ decision: 'approved' });
      await stop(runPromise);
    });

    it('switches agent and policy per message', async () => {
      const { runPromise } = await start();
      send('[test] plan first', 'plan:ask');
      await vi.waitFor(() => {
        expect(mocks.backendState.prompts).toHaveLength(1);
      });
      expect(mocks.backendState.setConfigOptionCalls).toEqual([{ configId: 'mode', value: 'plan' }]);
      expect(metadataAfterUpdates()).toMatchObject({ currentOperatingModeCode: 'plan:ask' });

      const handler = mocks.backendState.constructorArgs.permissionHandler;
      let settled = false;
      handler.handleToolCall('call-2', 'bash', { command: 'ls' }).then(() => { settled = true; }, () => { settled = true; });
      await new Promise((resolve) => setTimeout(resolve, 10));
      expect(settled).toBe(false);

      send('[test] back to auto', 'build:auto');
      await vi.waitFor(() => {
        expect(mocks.backendState.prompts).toHaveLength(2);
      });
      expect(metadataAfterUpdates()).toMatchObject({ currentOperatingModeCode: 'build:auto' });
      await expect(handler.handleToolCall('call-3', 'bash', { command: 'ls' })).resolves.toEqual({ decision: 'approved' });
      await stop(runPromise);
    });

    it('starts in ask mode when launched with it', async () => {
      const { runPromise } = await start('ask');
      expect(metadataAfterUpdates()).toMatchObject({ currentOperatingModeCode: 'build:ask' });
      send('[test] generic yolo', 'bypassPermissions');
      await vi.waitFor(() => {
        expect(mocks.backendState.prompts).toHaveLength(1);
      });
      expect(mocks.backendState.setConfigOptionCalls).toEqual([]);
      expect(metadataAfterUpdates()).toMatchObject({ currentOperatingModeCode: 'build:auto' });
      await stop(runPromise);
    });
  });

  describe('OpenCode resume', () => {
    const credentials = { token: 'token', encryption: { type: 'legacy' as const, secret: new Uint8Array(32) } };
    const metadataAfterUpdates = () => mocks.mockSession.updateMetadata.mock.calls
      .reduce((current: Record<string, unknown>, [update]) => update(current), {});

    async function runUntilStarted(resumeSessionId?: string) {
      const runPromise = runAcp({
        credentials,
        agentName: 'opencode',
        command: 'opencode',
        args: ['acp'],
        resumeSessionId,
      });
      await vi.waitFor(() => {
        expect(mocks.backendState.startSessionCalls).toBe(1);
        expect(mocks.getKillHandler()).toBeTypeOf('function');
      });
      await mocks.getKillHandler()!();
      await runPromise;
    }

    it('records the ACP session id as opencodeSessionId', async () => {
      await runUntilStarted();
      expect(mocks.backendState.constructorArgs.resumeSessionId).toBeUndefined();
      expect(metadataAfterUpdates()).toMatchObject({ opencodeSessionId: 'ses_agent_1' });
    });

    it('asks the backend to continue the session and records it before starting', async () => {
      mocks.backendState.opening = { kind: 'resumed', method: 'session/resume' };
      await runUntilStarted('ses_agent_1');
      expect(mocks.backendState.constructorArgs.resumeSessionId).toBe('ses_agent_1');
      expect(mocks.mockGetOrCreateSession).toHaveBeenCalledWith(expect.objectContaining({
        metadata: expect.objectContaining({ flavor: 'opencode', opencodeSessionId: 'ses_agent_1' }),
      }));
      expect(mocks.mockSession.sendSessionEvent).not.toHaveBeenCalledWith(expect.objectContaining({ type: 'message' }));
    });

    it('tells the user when the agent could not resume', async () => {
      mocks.backendState.opening = { kind: 'resume-failed', reason: 'session/load for ses_old failed: Session not found' };
      await runUntilStarted('ses_old');
      expect(mocks.mockSession.sendSessionEvent).toHaveBeenCalledWith({
        type: 'message',
        message: expect.stringContaining('Could not resume the previous opencode session'),
      });
      expect(metadataAfterUpdates()).toMatchObject({ opencodeSessionId: 'ses_agent_1' });
    });

    it('reattaches to the Happy session the daemon names instead of creating one', async () => {
      const env = {
        HAPPY_RECONNECT_SESSION_ID: 'happy-session-9',
        HAPPY_RECONNECT_ENCRYPTION_KEY: Buffer.alloc(32, 1).toString('base64'),
        HAPPY_RECONNECT_ENCRYPTION_VARIANT: 'dataKey',
        HAPPY_RECONNECT_SEQ: '12',
        HAPPY_RECONNECT_METADATA_VERSION: '3',
        HAPPY_RECONNECT_AGENT_STATE_VERSION: '4',
      };
      Object.assign(process.env, env);
      try {
        mocks.backendState.opening = { kind: 'resumed', method: 'session/resume' };
        await runUntilStarted('ses_agent_1');
      } finally {
        for (const key of Object.keys(env)) {
          delete process.env[key];
        }
      }
      expect(mocks.mockGetOrCreateSession).not.toHaveBeenCalled();
      expect(mocks.mockSetupOfflineReconnection).toHaveBeenCalledWith(expect.objectContaining({
        response: expect.objectContaining({ id: 'happy-session-9', seq: 12, metadataVersion: 3, agentStateVersion: 4 }),
      }));
      expect(mocks.mockSession.suppressNextArchiveSignal).toHaveBeenCalled();
      expect(mocks.mockSession.skipExistingMessages).toHaveBeenCalled();
    });
  });
});
