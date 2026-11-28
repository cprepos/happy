// Settings shared by the HTTP service and the MCP server. Secrets are read
// from files (paths below), never from argv or the environment's values.
import { readFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';

export function loadConfig(env = process.env) {
    // BROWSER_STACK_HOME / BROWSER_STACK_SECRETS; the HAPPY_BROWSER_* names still work.
    const home = env.BROWSER_STACK_HOME || env.HAPPY_BROWSER_HOME || join(homedir(), '.local/share/happy-browser');
    const secrets = env.BROWSER_STACK_SECRETS || env.HAPPY_BROWSER_SECRETS || join(home, 'secrets');
    const port = Number(env.BRIDGE_PORT || 6090);
    return {
        home,
        host: env.BRIDGE_HOST || '127.0.0.1',
        port,
        publicBase: env.BRIDGE_PUBLIC_BASE || `http://localhost:${port}`,
        bridgeUrl: env.BRIDGE_URL || `http://127.0.0.1:${port}`,
        autoBrowserUrl: env.AUTO_BROWSER_URL || 'http://127.0.0.1:8010',
        autoBrowserMcpUrl: env.AUTO_BROWSER_MCP_URL || `${(env.AUTO_BROWSER_URL || 'http://127.0.0.1:8010').replace(/\/+$/, '')}/mcp`,
        // The controller's port, which the secret filler is told so it types into the same browser.
        autoBrowserPort: Number(new URL(env.AUTO_BROWSER_URL || 'http://127.0.0.1:8010').port || 80),
        // The secret filler (browser-stack/browser/filler); off unless files.fillerToken exists.
        fillerUrl: env.FILLER_URL || 'http://127.0.0.1:6091',
        // Per-call limit for a forwarded auto-browser tool call.
        passthroughTimeoutS: Number(env.BRIDGE_PASSTHROUGH_TIMEOUT_S || 120),
        // Upper bound for browser_wait_for_human's timeout_s. Keep it below the
        // client's tool timeout (Happy Agent allows at most 600 s).
        waitMaxS: Math.max(5, Math.min(3600, Number(env.BRIDGE_WAIT_MAX_S || 3600))),
        novncUrl: env.NOVNC_URL || 'http://localhost:6080/vnc.html?autoconnect=true&resize=scale',
        storePath: env.BRIDGE_STORE || join(home, 'bridge/links.json'),
        idleMs: Number(env.BRIDGE_LINK_IDLE_HOURS || 12) * 3600_000,
        // The frame's shape (the browser viewport auto-browser screenshots), so the
        // phone page can size the frame box before the first frame arrives.
        frameWidth: Number(env.BRIDGE_FRAME_WIDTH) || 1920,
        frameHeight: Number(env.BRIDGE_FRAME_HEIGHT) || 1200,
        // One browser pod per chat (lib/pods.mjs), started through the launcher's socket. Off
        // (BRIDGE_PODS=0) the bridge drives the one shared browser at autoBrowserUrl.
        pods: {
            enabled: env.BRIDGE_PODS === '1',
            launcherSocket: env.BRIDGE_LAUNCHER_SOCKET || join(home, 'run/launcher.sock'),
            maxPods: Math.max(1, Math.min(32, Number(env.BRIDGE_MAX_PODS) || 8)),
            warm: Math.max(0, Math.min(2, Number(env.BRIDGE_POD_WARM ?? 1))),
            idleMs: Math.max(0.05, Number(env.BRIDGE_POD_IDLE_MIN) || 60) * 60_000,
            bases: {
                novnc: Number(env.POD_NOVNC_BASE || 6100),
                api: Number(env.POD_API_BASE || 8100),
                playwright: Number(env.POD_PLAYWRIGHT_BASE || 9300),
            },
            podsPath: env.BRIDGE_PODS_STORE || join(home, 'bridge/pods.json'),
            chatsPath: env.BRIDGE_CHATS_STORE || join(home, 'bridge/chats.json'),
        },
        // Optional second listener on a LAN address (lanConfig below): null when off.
        lan: lanConfig(env, port),
        // The box this bridge runs on (boxConfig below), or null when neither part is set.
        box: boxConfig(env),
        files: {
            apiToken: join(secrets, 'api-token'),
            vncPassword: join(secrets, 'vnc-password'),
            bridgeToken: join(secrets, 'bridge-token'),
            fillerToken: join(secrets, 'filler-client-token'),
        },
    };
}

export function readSecret(path) {
    const v = readFileSync(path, 'utf8').trim();
    if (!v) throw new Error(`empty secret file ${path}`);
    return v;
}

// A Happy Agent installation's health instanceId (~/.happy/agent/instance-id), as the app checks it.
const INSTANCE_ID = /^[a-z][a-z0-9]{23}$/;

// The box this bridge runs on, so the app opens a chat's live browser through that very computer:
// BOX_INSTANCE_ID (the host agent's instance id, which the app keeps for each paired computer)
// and BOX_HOST (the host name, as the CLI daemon reports it). browser.mk sets both from the host;
// a container's own os.hostname() is not the box's, and a BOX_HOST that is a container's name
// (Docker's 12 or 64 hex digit id) is left out too. A malformed id is left out, never guessed.
export const CONTAINER_NAME = /^(?:[0-9a-f]{12}|[0-9a-f]{64})$/;
export function boxConfig(env) {
    const id = String(env.BOX_INSTANCE_ID || '').trim();
    const instanceId = INSTANCE_ID.test(id) ? id : null;
    const name = String(env.BOX_HOST || '').replace(/[\u0000-\u001f\u007f]+/g, '').trim().slice(0, 253);
    const host = name && !CONTAINER_NAME.test(name.toLowerCase()) ? name : null;
    return instanceId || host ? { instance_id: instanceId, host } : null;
}

const IPV4 = /^(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(\.(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3}$/;

// The LAN listener, so Mac chats reach the live view without a tunnel. BRIDGE_LAN_BIND is one
// IPv4 address of this machine (never 0.0.0.0); BRIDGE_LAN_ALLOW the client addresses it serves,
// comma separated, at least one. It answers to the Host <bind>:<port> only, and its links use
// BRIDGE_LAN_PUBLIC_BASE (default http://<bind>:<port>). Unset BRIDGE_LAN_BIND: no LAN listener.
// A malformed setting throws, so the bridge refuses to start rather than listen wider.
export function lanConfig(env, port) {
    const bind = String(env.BRIDGE_LAN_BIND || '').trim();
    if (!bind) return null;
    if (!IPV4.test(bind) || bind === '0.0.0.0' || bind.startsWith('127.')) throw new Error(`BRIDGE_LAN_BIND must be one LAN IPv4 address of this machine, not ${JSON.stringify(bind)}`);
    const allow = String(env.BRIDGE_LAN_ALLOW || '').split(',').map((a) => a.trim()).filter(Boolean);
    if (!allow.length) throw new Error('BRIDGE_LAN_BIND is set but BRIDGE_LAN_ALLOW is empty: name the client addresses');
    for (const a of allow) if (!IPV4.test(a) || a === '0.0.0.0') throw new Error(`BRIDGE_LAN_ALLOW: ${JSON.stringify(a)} is not one IPv4 address`);
    const host = `${bind}:${port}`;
    const publicBase = String(env.BRIDGE_LAN_PUBLIC_BASE || `http://${host}`).replace(/\/+$/, '');
    return { bind, port, allow, allowedHosts: [host], publicBase };
}
