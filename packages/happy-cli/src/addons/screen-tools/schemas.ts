/**
 * The two agent-facing screen tools, as the model sees them: names,
 * descriptions and argument shapes. Shared by the happy MCP server
 * (`./index.ts`, hooked into src/claude/utils/startHappyServer.ts) and the
 * Codex STDIO bridge (`./stdioForward.ts`), so the two never drift.
 *
 * Pure: zod only. The STDIO bridge imports this and must never print to stdout.
 *
 * Neither tool takes a machine id, a client id or an email: the machine is
 * the one this session runs on, filled in server-side. Neither tool ever
 * carries, returns or reports a secret value.
 */

import { z } from 'zod';

export const SCREEN_REQUEST_HUMAN = 'screen_request_human';
export const REQUEST_DEVICE_SECRET = 'request_device_secret';
export const SCREEN_TOOL_NAMES = [SCREEN_REQUEST_HUMAN, REQUEST_DEVICE_SECRET] as const;

/** Hint fields and the screen id are shown on the phone as untrusted text. */
export const HINT_MAX = 200;
export const REASON_MAX = 500;
const SCREEN_ID = /^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$/;
/** A live browser link id, as the bridge mints them (lib/store.mjs ID_PATTERN). */
const LINK_ID = /^[0-9a-f]{32}$/;

const screenId = z.string().regex(SCREEN_ID, 'a display id from this machine, e.g. "display-1"');

export const screenRequestHumanShape = {
    reason: z.string().trim().min(1).max(REASON_MAX)
        .describe('What you need the user to see or do on the desktop, in a sentence. Shown to the user as your words.'),
    screenId: screenId.optional()
        .describe('Which display of this machine, e.g. "display-1". Leave it out for the main display.'),
};

export const deviceSecretTargetSchema = z.discriminatedUnion('kind', [
    z.object({
        kind: z.literal('screen'),
        screenId: screenId.optional().describe('Which display of this machine. Leave it out for the main display.'),
    }).strict(),
    z.object({
        kind: z.literal('browser'),
        linkId: z.string().regex(LINK_ID, 'the 32-hex id at the end of the live browser link (/live/<id>)')
            .describe('The live browser link id: the 32 hex characters after /live/ in the session\'s live link.'),
    }).strict(),
]);

export const requestDeviceSecretShape = {
    hint: z.object({
        host: z.string().trim().min(1).max(HINT_MAX).optional()
            .describe('The site or host the sign-in is for, e.g. "github.com".'),
        label: z.string().trim().min(1).max(HINT_MAX).optional()
            .describe('What is being asked for, e.g. "GitHub password" or "macOS login".'),
    }).strict().describe('A hint for the user. Never a vault item name, never a value.'),
    target: deviceSecretTargetSchema
        .describe('Where the user will put the credential: a display of this machine ({kind: "screen"}) or a live browser ({kind: "browser", linkId}).'),
};

export const SCREEN_REQUEST_HUMAN_DESCRIPTION =
    'Ask the user to open the live view of this machine\'s desktop on their phone, to watch or to take control ' +
    '(a login, a system dialog, anything you cannot or must not do yourself). It shows them a "Needs you" card ' +
    'with your reason. Returns {requestId} at once; it does not wait. The machine is always the one this chat ' +
    'runs on. Never ask the user to type a password in chat.';

export const REQUEST_DEVICE_SECRET_DESCRIPTION =
    'Ask the user to supply a credential from their own password manager on their phone (Bitwarden, 1Password), ' +
    'for a sign-in on this machine\'s desktop or in a live browser. The user picks the item and approves it on the ' +
    'phone, and the phone types or pastes it into the viewer itself. The value NEVER reaches you, this tool, the ' +
    'chat or any server: you get only {requestId}, and no result ever says whether it was filled, cancelled or ' +
    'what it was. Give a hint (host, label) only; never name a vault item. Afterwards, for the desktop, wait for the ' +
    'user; for a browser, call browser_wait_for_human. Never ask the user to type a password in chat.';

export const DEVICE_SECRET_ASKED =
    'Asked the user\'s password manager on their phone. You will not receive the value or any status; wait for the user to release control.';
