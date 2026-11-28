/**
 * The screen tools on the Codex STDIO bridge (src/codex/happyMcpStdioBridge.ts,
 * one `// addons` hook): the same names, descriptions and argument shapes as
 * the happy HTTP MCP server, each call forwarded to it unchanged.
 *
 * The bridge speaks MCP over stdout, so nothing here may print.
 */

import type { McpServer } from '@modelcontextprotocol/sdk/server/mcp.js';
import type { Client } from '@modelcontextprotocol/sdk/client/index.js';
import type { CallToolResult } from '@modelcontextprotocol/sdk/types.js';
import {
    REQUEST_DEVICE_SECRET,
    REQUEST_DEVICE_SECRET_DESCRIPTION,
    SCREEN_REQUEST_HUMAN,
    SCREEN_REQUEST_HUMAN_DESCRIPTION,
    requestDeviceSecretShape,
    screenRequestHumanShape,
} from './schemas';

export function registerScreenToolForwarders(server: McpServer, httpClient: () => Promise<Client>): void {
    const forward = (name: string) => async (args: Record<string, unknown>): Promise<CallToolResult> => {
        try {
            const client = await httpClient();
            return await client.callTool({ name, arguments: args }) as CallToolResult;
        } catch (error) {
            return { content: [{ type: 'text', text: `${name} failed: ${error instanceof Error ? error.message : String(error)}` }], isError: true };
        }
    };
    server.registerTool(SCREEN_REQUEST_HUMAN, { description: SCREEN_REQUEST_HUMAN_DESCRIPTION, inputSchema: screenRequestHumanShape }, forward(SCREEN_REQUEST_HUMAN));
    server.registerTool(REQUEST_DEVICE_SECRET, { description: REQUEST_DEVICE_SECRET_DESCRIPTION, inputSchema: requestDeviceSecretShape }, forward(REQUEST_DEVICE_SECRET));
}
