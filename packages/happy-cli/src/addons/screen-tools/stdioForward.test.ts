import type { Client } from '@modelcontextprotocol/sdk/client/index.js';
import type { McpServer } from '@modelcontextprotocol/sdk/server/mcp.js';
import { describe, expect, it, vi } from 'vitest';
import {
  REQUEST_DEVICE_SECRET, REQUEST_DEVICE_SECRET_DESCRIPTION, SCREEN_REQUEST_HUMAN, SCREEN_REQUEST_HUMAN_DESCRIPTION,
  requestDeviceSecretShape, screenRequestHumanShape,
} from './schemas';
import { registerScreenToolForwarders } from './stdioForward';

type Handler = (args: Record<string, unknown>) => Promise<unknown>;

function fakeServer() {
  const tools = new Map<string, { config: Record<string, unknown>; handler: Handler }>();
  const server = { registerTool: (name: string, config: Record<string, unknown>, handler: Handler) => tools.set(name, { config, handler }) };
  return { server: server as unknown as McpServer, tools };
}

describe('registerScreenToolForwarders', () => {
  it('registers the same names, descriptions and shapes as the HTTP server', () => {
    const { server, tools } = fakeServer();
    registerScreenToolForwarders(server, async () => ({}) as Client);
    expect([...tools.keys()]).toEqual([SCREEN_REQUEST_HUMAN, REQUEST_DEVICE_SECRET]);
    expect(tools.get(SCREEN_REQUEST_HUMAN)!.config).toEqual({ description: SCREEN_REQUEST_HUMAN_DESCRIPTION, inputSchema: screenRequestHumanShape });
    expect(tools.get(REQUEST_DEVICE_SECRET)!.config).toEqual({ description: REQUEST_DEVICE_SECRET_DESCRIPTION, inputSchema: requestDeviceSecretShape });
  });

  it('forwards each call unchanged and returns the result as is', async () => {
    const { server, tools } = fakeServer();
    const result = { content: [{ type: 'text', text: '{"requestId":"r1"}' }], isError: false };
    const callTool = vi.fn(async () => result);
    registerScreenToolForwarders(server, async () => ({ callTool }) as unknown as Client);
    const args = { hint: { host: 'github.com' }, target: { kind: 'screen' } };
    expect(await tools.get(REQUEST_DEVICE_SECRET)!.handler(args)).toBe(result);
    expect(callTool).toHaveBeenCalledWith({ name: REQUEST_DEVICE_SECRET, arguments: args });
  });

  it('turns a failure into an error result', async () => {
    const { server, tools } = fakeServer();
    registerScreenToolForwarders(server, async () => { throw new Error('no http server'); });
    expect(await tools.get(SCREEN_REQUEST_HUMAN)!.handler({ reason: 'x' })).toEqual({
      content: [{ type: 'text', text: 'screen_request_human failed: no http server' }], isError: true,
    });
  });
});
