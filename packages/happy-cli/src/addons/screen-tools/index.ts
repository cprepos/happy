/**
 * The agent-facing screen tools on the happy MCP server (one `// addons` hook
 * in src/claude/utils/startHappyServer.ts, next to change_title):
 *
 *   screen_request_human({reason, screenId?})
 *     -> session message ScreenRequestHuman; returns {requestId}
 *   request_device_secret({hint: {host?, label?}, target})
 *     -> session message DeviceSecretRequest; returns {requestId} only
 *
 * Both are sent like other session events: `sendSessionEvent`, so the body is
 * `{role: 'agent', content: {id: requestId, type: 'event', data: <message>}}`,
 * end-to-end encrypted with the session key. The phone reads `data.type`.
 *
 * Secret isolation: no value ever passes through here, in either direction.
 * The agent can only ask; nothing comes back, not even "filled" or
 * "cancelled". The machine id comes from this session's metadata, never from
 * tool arguments.
 */

import { randomUUID } from 'node:crypto';
import type { McpServer } from '@modelcontextprotocol/sdk/server/mcp.js';
import type { CallToolResult } from '@modelcontextprotocol/sdk/types.js';
import { z } from 'zod';
import type { ApiSessionClient } from '@/api/apiSession';
import { logger } from '@/ui/logger';
import { detectScreens } from '@/addons/screens';
import {
    DeviceSecretRequestSchema,
    ScreenRequestHumanSchema,
    type DeviceSecretRequest,
    type DeviceSecretTarget,
    type ScreenRequestHuman,
} from '@/addons/screens/messages';
import {
    DEVICE_SECRET_ASKED,
    REQUEST_DEVICE_SECRET,
    REQUEST_DEVICE_SECRET_DESCRIPTION,
    SCREEN_REQUEST_HUMAN,
    SCREEN_REQUEST_HUMAN_DESCRIPTION,
    requestDeviceSecretShape,
    screenRequestHumanShape,
} from './schemas';

export { SCREEN_TOOL_NAMES } from './schemas';

const DETECT_TIMEOUT_MS = 5_000;

type SessionEvent = Parameters<ApiSessionClient['sendSessionEvent']>[0];
type ScreenMessage = ScreenRequestHuman | DeviceSecretRequest;
type DeviceSecretArgs = z.infer<z.ZodObject<typeof requestDeviceSecretShape>>;

/** Untrusted text for the phone: control characters become spaces. */
const clean = (text: string): string => text.replace(/[\u0000-\u001f\u007f-\u009f\u2028\u2029]+/g, ' ').trim();

const text = (body: string, isError = false): CallToolResult => ({ content: [{ type: 'text', text: body }], isError });

/**
 * Sent as a session event: `sendSessionEvent`'s own union does not name these
 * types, and the encrypted body is the same either way. The event id is the
 * request id, so the phone can de-duplicate.
 */
function send(client: ApiSessionClient, message: ScreenMessage): void {
    client.sendSessionEvent(message as unknown as SessionEvent, message.requestId);
}

/** The main display's id (or the named one, checked), or an error for the agent. */
async function resolveScreenId(requested: string | undefined): Promise<{ screenId: string } | { error: string }> {
    let screens: Awaited<ReturnType<typeof detectScreens>> = [];
    try {
        screens = await Promise.race([
            detectScreens(),
            new Promise<never>((_, reject) => setTimeout(() => reject(new Error('timed out')), DETECT_TIMEOUT_MS).unref()),
        ]);
    } catch (error) {
        logger.debug('[screen-tools] display detection failed:', error);
    }
    if (requested) {
        // Detection that found nothing cannot say the id is wrong; the phone checks it against the machine's list.
        if (screens.length && !screens.some((s) => s.id === requested)) {
            return { error: `No display "${requested}" on this machine. Displays: ${screens.map((s) => s.id).join(', ')}.` };
        }
        return { screenId: requested };
    }
    const main = screens.find((s) => s.primary) ?? screens[0];
    return main ? { screenId: main.id } : { error: 'This machine has no display the user can view (no VNC screen sharing found).' };
}

async function deviceSecretTarget(client: ApiSessionClient, target: DeviceSecretArgs['target']): Promise<{ target: DeviceSecretTarget } | { error: string }> {
    if (target.kind === 'browser') return { target: { kind: 'browser', linkId: target.linkId } };
    const machineId = client.getMetadata()?.machineId;
    if (!machineId) return { error: 'This session does not know its machine, so a desktop target is not possible here.' };
    const screen = await resolveScreenId(target.screenId);
    if ('error' in screen) return screen;
    return { target: { kind: 'screen', machineId, screenId: screen.screenId } };
}

/** Adds the two tools to one per-request happy MCP server. */
export function registerScreenTools(mcp: McpServer, client: ApiSessionClient): void {
    mcp.registerTool(SCREEN_REQUEST_HUMAN, {
        title: 'Ask the user to look at this machine\'s desktop',
        description: SCREEN_REQUEST_HUMAN_DESCRIPTION,
        inputSchema: screenRequestHumanShape,
    }, async (args) => {
        const machineId = client.getMetadata()?.machineId;
        const message = ScreenRequestHumanSchema.parse({
            type: 'screen-request-human',
            requestId: randomUUID(),
            reason: clean(args.reason),
            ...(machineId ? { machineId } : {}),
            ...(args.screenId ? { screenId: args.screenId } : {}),
        });
        try {
            send(client, message);
        } catch (error) {
            logger.debug('[screen-tools] screen_request_human not sent:', error);
            return text('Could not reach the user\'s phone right now. Try again shortly.', true);
        }
        logger.debug(`[screen-tools] screen_request_human sent requestId=${message.requestId}`);
        return text(JSON.stringify({ requestId: message.requestId }));
    });

    mcp.registerTool(REQUEST_DEVICE_SECRET, {
        title: 'Ask the user\'s phone password manager for a credential',
        description: REQUEST_DEVICE_SECRET_DESCRIPTION,
        inputSchema: requestDeviceSecretShape,
    }, async (args) => {
        const resolved = await deviceSecretTarget(client, args.target);
        if ('error' in resolved) return text(resolved.error, true);
        const host = args.hint.host ? clean(args.hint.host) : '';
        const label = args.hint.label ? clean(args.hint.label) : '';
        const message = DeviceSecretRequestSchema.parse({
            type: 'device-secret-request',
            requestId: randomUUID(),
            hint: { ...(host ? { host } : {}), ...(label ? { label } : {}) },
            target: resolved.target,
        });
        try {
            send(client, message);
        } catch (error) {
            logger.debug('[screen-tools] request_device_secret not sent:', error);
            return text('Could not reach the user\'s phone right now. Try again shortly.', true);
        }
        // Only the id: the request's fate is never reported, so there is nothing to probe.
        logger.debug(`[screen-tools] request_device_secret sent requestId=${message.requestId} target=${message.target.kind}`);
        return { content: [{ type: 'text', text: JSON.stringify({ requestId: message.requestId }) }, { type: 'text', text: DEVICE_SECRET_ASKED }], isError: false };
    });
}
