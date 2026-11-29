#!/usr/bin/env node
// The checks and steps of a graceful browser-stack restart (selfhost/hive/node-services.sh, for
// make update-all / hive-services on the hive). Run on the host; reads the bridge and controller
// tokens from $HAPPY_BROWSER_HOME/secrets and never prints them, a URL or a full id.
//
//   stack-restart.mjs drain <launcher|bridge> <wait_s>
//       Wait (bounded) until the bridge is idle enough: `launcher` (also docker-proxy) needs no pod
//       start, stop or restart under way; `bridge` also needs no request in flight, no held link
//       and no open live view. A bridge without GET /api/drain (older code) is judged by its pods'
//       states and its held links, then a 15 s window with no request in its log.
//   stack-restart.mjs controller-idle <wait_s>
//       Wait (bounded) until the shared controller (BROWSER_API, :8010) has no live session.
//   stack-restart.mjs snapshot <file>      the bridge's sessions (GET /api/sessions) into <file>
//   stack-restart.mjs compare <file> <wait_s>
//       Until <wait_s>: the bridge shows the same pods (slot, pod, chat, session id) as <file>.
//   stack-restart.mjs pods                 one line per pod: slot state chat (chat prefix or -)
//   stack-restart.mjs pod-restart <slot> <wait_s>
//       POST /api/pod/restart, then check: the same session id as before, the same tab hosts
//       and the same tab in front.
//   stack-restart.mjs mcp-check <mcp.mjs>
//       A new stdio MCP server lists the browser's tools through the bridge (as a chat does).
//   stack-restart.mjs agent-mcp <always|changed> <mcp.mjs> <wait_s|plan>
//       The upstream Happy Agent daemon keeps one long-lived stdio MCP server (this repo's
//       mcp.mjs) for its chats, and nothing else restarts it, so its chats keep old bridge-client
//       code. Once the agent has no run under way (bounded wait), stop that server (SIGTERM, never
//       SIGKILL); the agent starts it again on its own, from the current code. `changed` only when
//       it started before the newest bridge client file; `plan` only prints what would happen.
//
// Exit: 0 done/idle, 3 deferred (busy past the wait), 1 a real failure, 4 not supported by the
// running code (an older bridge or launcher).
import { readFileSync, writeFileSync, readdirSync, statSync, openSync, readSync, fstatSync, closeSync } from 'node:fs';
import { spawn, execFileSync } from 'node:child_process';
import { join, dirname } from 'node:path';

const home = process.env.HAPPY_BROWSER_HOME || join(process.env.HOME, '.local/share/happy-browser');
const BRIDGE = process.env.BROWSER_BRIDGE || 'http://127.0.0.1:6090';
const API = process.env.BROWSER_API || 'http://127.0.0.1:8010';
const BRIDGE_CONTAINER = process.env.BRIDGE_CONTAINER || 'happy-browser-bridge-1';
const secret = (n) => readFileSync(join(home, 'secrets', n), 'utf8').trim();
// A route the running bridge does not have: 405 for a GET it does not know, 404 for a POST.
const OLD = (r) => r.status === 405 || (r.status === 404 && !r.json?.code);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
process.stdout.on('error', () => {});
const out = (s) => process.stdout.write(`${s}\n`);
const fail = (s, code = 1) => { out(s); process.exit(code); };

async function bridge(path, { method = 'GET', body, timeoutMs = 10_000 } = {}) {
    const res = await fetch(BRIDGE + path, {
        method,
        headers: { Authorization: `Bearer ${secret('bridge-token')}`, ...(body ? { 'Content-Type': 'application/json' } : {}) },
        body: body ? JSON.stringify(body) : undefined,
        signal: AbortSignal.timeout(timeoutMs),
    });
    let json = null;
    try { json = await res.json(); } catch {}
    return { status: res.status, json };
}

// An older bridge: no /api/drain. Busy while a pod is starting or stopping, a link is held, or (for
// the bridge itself) its log shows a request within the last 15 s.
async function legacyDrain(scope) {
    const r = await bridge('/api/pods');
    const rows = [...(Array.isArray(r.json?.pods) ? r.json.pods : []), ...(Array.isArray(r.json?.chats) ? r.json.chats : [])];
    const moving = rows.filter((p) => /^(starting|stopping|restarting)$/.test(p?.state)).length;
    if (moving) return { idle: false, why: `${moving} pod(s) starting or stopping` };
    if (scope === 'launcher') return { idle: true, why: 'no pod starting or stopping (older bridge: no /api/drain)' };
    let held = 0;
    try { held = (JSON.parse(readFileSync(join(home, 'bridge/links.json'), 'utf8')).links || []).filter((l) => l.status === 'user' || l.status === 'takeover').length; } catch {}
    if (held) return { idle: false, why: `${held} held link(s)` };
    let recent = '';
    try { recent = execFileSync('docker', ['logs', '--since', '15s', BRIDGE_CONTAINER], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] }); } catch {}
    const reqs = recent.split('\n').filter((l) => /\b(GET|POST|DELETE|PUT)\b/.test(l) && !/healthz|\/api\/(pods|drain|sessions)/.test(l)).length;
    if (reqs) return { idle: false, why: `${reqs} request(s) in the last 15 s` };
    return { idle: true, why: 'no held link, no pod moving, no request for 15 s (older bridge: no /api/drain)' };
}

async function drainOnce(scope) {
    const r = await bridge('/api/drain');
    if (OLD(r)) return legacyDrain(scope);
    if (r.status !== 200 || !r.json) throw new Error(`GET /api/drain: HTTP ${r.status}`);
    const d = r.json;
    const moving = d.starting + d.stopping + d.restarting;
    if (scope === 'launcher') return { idle: !moving, why: moving ? `${d.starting} starting, ${d.stopping} stopping, ${d.restarting} restarting` : 'no pod starting, stopping or restarting' };
    if (d.idle) return { idle: true, why: 'no request in flight, no held link, no live view open, no pod moving' };
    const parts = [];
    if (d.inflight) parts.push(`${d.inflight} request(s) in flight (${[...new Set(d.inflight_routes)].join(', ')})`);
    if (d.held_links) parts.push(`${d.held_links} held link(s)`);
    if (d.tunnels) parts.push(`${d.tunnels} live view(s) open`);
    if (moving) parts.push(`${moving} pod(s) moving`);
    return { idle: false, why: parts.join(', ') };
}

async function drain(scope, waitS) {
    if (scope !== 'launcher' && scope !== 'bridge') fail('usage: drain <launcher|bridge> <wait_s>');
    const deadline = Date.now() + waitS * 1000;
    let last;
    for (;;) {
        last = await drainOnce(scope);
        if (last.idle) return out(`idle: ${last.why}`);
        if (Date.now() >= deadline) fail(`deferred: busy (${last.why}) after ${waitS} s`, 3);
        await sleep(2000);
    }
}

async function controllerIdle(waitS) {
    const deadline = Date.now() + waitS * 1000;
    for (;;) {
        const res = await fetch(API + '/sessions', { headers: { Authorization: `Bearer ${secret('api-token')}` }, signal: AbortSignal.timeout(10_000) });
        if (!res.ok) fail(`GET /sessions on the shared controller: HTTP ${res.status}`);
        const body = await res.json();
        const list = Array.isArray(body) ? body : (body.sessions || body.items || []);
        const live = list.filter((s) => !/^(closed|ended|terminated|failed|interrupted)$/.test(String(s?.status || ''))).length;
        if (!live) return out('idle: no live session in the shared controller');
        if (Date.now() >= deadline) fail(`deferred: busy (${live} live session(s) in the shared controller) after ${waitS} s`, 3);
        await sleep(2000);
    }
}

async function sessions() {
    const r = await bridge('/api/sessions', { timeoutMs: 30_000 });
    if (OLD(r)) return null;
    if (r.status !== 200 || !r.json) throw new Error(`GET /api/sessions: HTTP ${r.status}`);
    return r.json.sessions || [];
}
const shape = (rows) => rows.map((r) => `${r.slot}:${r.pod}:${r.chat || '-'}:${r.session_id ? r.session_id.slice(0, 8) : '-'}`).sort().join(' ');
const tabsLine = (tabs) => (tabs || []).map((t) => `${t.host}${t.active ? '*' : ''}`).join(', ') || '(none)';

async function snapshot(file) {
    const rows = await sessions();
    if (rows === null) {
        // An older bridge: its pod listing (slot, state, chat prefix) without session ids.
        const r = await bridge('/api/pods');
        const legacy = (Array.isArray(r.json?.pods) ? r.json.pods : []).map((p) => ({ slot: p.slot, state: p.state, chat: p.chat || null }));
        writeFileSync(file, JSON.stringify({ legacy: true, rows: legacy }));
        return out(`${legacy.length} pod(s) (older bridge, no session ids): ${legacy.map((p) => `slot ${p.slot} ${p.state}${p.chat ? ` chat ${p.chat}…` : ''}`).join('; ') || 'none'}`);
    }
    writeFileSync(file, JSON.stringify({ rows }));
    out(`${rows.length} pod(s): ${rows.map((r) => `slot ${r.slot} ${r.state}${r.chat ? ` chat ${r.chat}… session ${r.session_id ? r.session_id.slice(0, 8) + '…' : '-'} tabs ${tabsLine(r.tabs)}` : ''}`).join('; ') || 'none'}`);
}

async function compare(file, waitS) {
    const before = JSON.parse(readFileSync(file, 'utf8'));
    const deadline = Date.now() + waitS * 1000;
    let now = null, err = null;
    for (;;) {
        try { now = await sessions(); err = null; } catch (e) { err = e; }
        if (!err && now !== null && before.rows) {
            // The pods the old bridge had, each with the same chat and session (a spare may have
            // been claimed in between). From an older bridge: the same slot and chat only.
            const want = before.rows.filter((r) => r.state === 'assigned');
            const same = (n, w) => n.slot === w.slot && n.chat === w.chat && (before.legacy || (n.pod === w.pod && n.session_id === w.session_id));
            const missing = want.filter((w) => !now.some((n) => same(n, w)));
            const settled = !now.some((n) => /^(starting|adopting|restarting)$/.test(n.state));
            if (!missing.length && settled) return out(`same sessions: ${want.length} assigned pod(s) kept their chat${before.legacy ? '' : ' and session id'} (${shape(before.legacy ? now.filter((n) => n.state === 'assigned') : want) || 'none'})`);
            if (Date.now() >= deadline) fail(`sessions differ after the restart: missing ${shape(missing)}; now ${shape(now)}`);
        } else if (Date.now() >= deadline) {
            fail(`cannot read the sessions after the restart: ${err ? err.message : 'no GET /api/sessions'}`);
        }
        await sleep(2000);
    }
}

async function podsList() {
    let rows = await sessions();
    if (rows === null) {
        const r = await bridge('/api/pods');
        rows = (Array.isArray(r.json?.pods) ? r.json.pods : []).map((p) => ({ slot: p.slot, state: p.state, chat: p.chat || null }));
    }
    for (const r of rows) out(`${r.slot} ${r.state} ${r.chat || '-'}`);
}

async function podRestart(slot, waitS) {
    const before = (await sessions() || []).find((r) => r.slot === slot);
    if (!before) fail(`no pod in slot ${slot}`);
    const r = await bridge('/api/pod/restart', { method: 'POST', body: { slot, wait_s: waitS }, timeoutMs: (waitS + 240) * 1000 });
    if (OLD(r)) fail('the bridge has no POST /api/pod/restart (older code)', 4);
    if (r.status !== 200 || !r.json) fail(`slot ${slot}: restart failed: ${r.json?.error || `HTTP ${r.status}`}${r.json?.code ? ` (${r.json.code})` : ''}`);
    const x = r.json;
    if (x.outcome === 'deferred') fail(`slot ${slot}${x.chat ? ` (chat ${x.chat}…)` : ''}: deferred: busy (${x.why})`, 3);
    if (x.outcome === 'replaced_spare') return out(`slot ${slot}: a spare; replaced by a new one on the current code`);
    if (x.outcome !== 'restarted') fail(`slot ${slot}: unexpected outcome ${x.outcome}`);
    const problems = [];
    if (before.session_id && x.session_id !== before.session_id) problems.push('the session id changed');
    const hosts = (t) => (t || []).map((y) => y.host).join(' ');
    if (hosts(x.tabs_before) !== hosts(x.tabs_after)) problems.push(`tabs before ${tabsLine(x.tabs_before)}, after ${tabsLine(x.tabs_after)}`);
    const front = (t) => (t || []).findIndex((y) => y.active);
    if (front(x.tabs_before) !== front(x.tabs_after)) problems.push('another tab is in front');
    const after = (await sessions() || []).find((y) => y.slot === slot);
    if (!after || after.state !== 'assigned' || after.session_id !== x.session_id) problems.push(`the bridge shows slot ${slot} as ${after ? after.state : 'gone'}`);
    if (problems.length) fail(`slot ${slot} (chat ${x.chat}…) restarted, but ${problems.join('; ')}`);
    out(`slot ${slot} (chat ${x.chat}…): restarted on the new code; same session ${x.session_id.slice(0, 8)}…; tabs ${tabsLine(x.tabs_after)}`);
}

// As a chat's stdio MCP server: initialize, then tools/list, which goes through the bridge. No chat
// identity is passed, so it never touches a chat's browser.
async function mcpCheck(path) {
    const IDENT = /^(CLAUDE_CODE_SESSION_ID|CLAUDE_SESSION_ID|CODEX_.*SESSION.*|HAPPY_[A-Z_]*(SESSION|CHAT|THREAD)[A-Z_]*|BROWSER_CHAT_ID)$/;
    const env = Object.fromEntries(Object.entries(process.env).filter(([k]) => !IDENT.test(k)));
    const child = spawn(process.execPath, [path], { env, stdio: ['pipe', 'pipe', 'ignore'] });
    const timer = setTimeout(() => { child.kill(); fail('mcp-check: no tools/list answer within 30 s'); }, 30_000);
    let buf = '';
    const send = (m) => child.stdin.write(JSON.stringify(m) + '\n');
    child.stdout.on('data', (d) => {
        buf += d;
        let i;
        while ((i = buf.indexOf('\n')) >= 0) {
            const line = buf.slice(0, i); buf = buf.slice(i + 1);
            let m; try { m = JSON.parse(line); } catch { continue; }
            if (m.id === 1) {
                send({ jsonrpc: '2.0', method: 'notifications/initialized' });
                send({ jsonrpc: '2.0', id: 2, method: 'tools/list', params: {} });
            } else if (m.id === 2) {
                clearTimeout(timer);
                child.kill();
                const names = (m.result?.tools || []).map((t) => t.name);
                if (!names.includes('browser_observe')) fail(`mcp-check: ${names.length} tool(s), but not the browser's own (browser_observe): the bridge did not answer`);
                out(`a new stdio MCP server lists ${names.length} tools, the browser's included (through the bridge)`);
                process.exit(0);
            }
        }
    });
    send({ jsonrpc: '2.0', id: 1, method: 'initialize', params: { protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 'stack-restart', version: '1' } } });
}

// /proc helpers (the agent's container shares the host's pid namespace).
const BOOT = Number(/btime (\d+)/.exec(readFileSync('/proc/stat', 'utf8'))[1]);
const HZ = 100;
function proc(pid) {
    try {
        const argv = readFileSync(`/proc/${pid}/cmdline`, 'utf8').split('\0').filter(Boolean);
        const st = readFileSync(`/proc/${pid}/stat`, 'utf8');
        const f = st.slice(st.lastIndexOf(')') + 2).split(' ');
        return { pid: Number(pid), ppid: Number(f[1]), argv, started: (BOOT + Number(f[19]) / HZ) * 1000 };
    } catch { return null; }
}
const procs = () => readdirSync('/proc').filter((d) => /^\d+$/.test(d)).map(proc).filter(Boolean);
const isAgentDaemon = (p) => p && p.argv.some((x) => x.endsWith('/happy-agent-linux-x64')) && p.argv.includes('run');
const alive = (pid) => { try { process.kill(pid, 0); return true; } catch { return false; } };

// Runs under way in the agent: agent:run:start lines (since the daemon started) without a finish.
function agentRunsOpen(sinceMs) {
    const log = join(process.env.HAPPY_AGENT_HOME || join(process.env.HOME, '.local/share/happy-agent/.happy/agent'), 'observation/agent.log');
    let fd;
    try { fd = openSync(log, 'r'); } catch { return null; }
    try {
        const size = fstatSync(fd).size, len = Math.min(size, 4 << 20), buf = Buffer.alloc(len);
        readSync(fd, buf, 0, len, size - len);
        const open = new Set();
        for (const line of buf.toString('utf8').split('\n')) {
            const m = /"time":"([^"]+)".*"msg":"agent:run:(start|finish) [^"]*?loopId=\\"(\w+)\\"/.exec(line);
            if (!m || Date.parse(m[1]) < sinceMs) continue;
            if (m[2] === 'start') open.add(m[3]); else open.delete(m[3]);
        }
        return open.size;
    } finally { closeSync(fd); }
}

async function agentMcp(mode, mcpPath, waitS, plan) {
    if (!['always', 'changed'].includes(mode) || !mcpPath) fail('usage: agent-mcp <always|changed> <mcp.mjs> <wait_s|plan>');
    const all = procs();
    const byPid = new Map(all.map((p) => [p.pid, p]));
    const servers = all.filter((p) => p.argv.some((x) => x.endsWith('/bridge/mcp.mjs')) && isAgentDaemon(byPid.get(p.ppid)));
    if (!servers.length) { out('no Happy Agent browser MCP server running (it starts one on first use)'); return; }
    const dir = dirname(mcpPath);
    const newest = Math.max(statSync(mcpPath).mtimeMs, ...readdirSync(join(dir, 'lib')).filter((f) => f.endsWith('.mjs')).map((f) => statSync(join(dir, 'lib', f)).mtimeMs));
    const when = (ms) => new Date(ms).toISOString().slice(0, 16) + 'Z';
    const todo = servers.filter((p) => mode !== 'changed' || p.started < newest);
    for (const p of servers) out(`Happy Agent browser MCP server pid ${p.pid}, up since ${when(p.started)}${p.started < newest ? ' (older than the bridge client code)' : ''}`);
    if (!todo.length) { out('Happy Agent browser MCP server: up to date'); return; }
    if (plan) { out(`would stop ${todo.length} of them once the agent has no run under way; the agent starts it again`); return; }
    const daemon = byPid.get(todo[0].ppid);
    const deadline = Date.now() + waitS * 1000;
    for (;;) {
        const n = agentRunsOpen(daemon.started);
        if (n === null) fail('agent-mcp: cannot read the agent observation log, so cannot tell whether it is idle', 3);
        if (n === 0) break;
        if (Date.now() >= deadline) fail(`deferred: busy (the Happy Agent has ${n} run(s) under way after ${waitS} s)`, 3);
        await sleep(3000);
    }
    const before = new Set(servers.map((p) => p.pid));
    for (const p of todo) process.kill(p.pid, 'SIGTERM');
    for (let i = 0; i < 20 && todo.some((p) => alive(p.pid)); i++) await sleep(500);
    const left = todo.filter((p) => alive(p.pid));
    if (left.length) fail(`agent-mcp: pid ${left.map((p) => p.pid).join(', ')} did not stop on SIGTERM within 10 s (left running, not killed)`);
    out(`stopped the old server (pid ${todo.map((p) => p.pid).join(', ')})`);
    for (let i = 0; i < 40; i++) {
        const fresh = procs().filter((p) => p.ppid === daemon.pid && !before.has(p.pid) && p.argv.some((x) => x.endsWith('/bridge/mcp.mjs')));
        if (fresh.length) { out(`the Happy Agent started it again: pid ${fresh.map((p) => p.pid).join(', ')} on the current code`); return; }
        await sleep(500);
    }
    out('the Happy Agent has not started it again yet; it does on its next browser call, from the current code');
}

const [cmd, a, b, c] = process.argv.slice(2);
const int = (v, what) => { const n = Number(v); if (!Number.isInteger(n) || n < 0) fail(`bad ${what}: ${v}`); return n; };
try {
    if (cmd === 'drain') await drain(a, int(b ?? 120, 'wait_s'));
    else if (cmd === 'controller-idle') await controllerIdle(int(a ?? 120, 'wait_s'));
    else if (cmd === 'snapshot') await snapshot(a);
    else if (cmd === 'compare') await compare(a, int(b ?? 60, 'wait_s'));
    else if (cmd === 'pods') await podsList();
    else if (cmd === 'pod-restart') await podRestart(int(a, 'slot'), int(b ?? 120, 'wait_s'));
    else if (cmd === 'mcp-check') await mcpCheck(a);
    else if (cmd === 'agent-mcp') await agentMcp(a, b, c === 'plan' ? 0 : int(c ?? 120, 'wait_s'), c === 'plan');
    else fail('usage: stack-restart.mjs drain|controller-idle|snapshot|compare|pods|pod-restart|mcp-check|agent-mcp ...');
} catch (err) {
    fail(`${cmd}: ${err.message}`);
}
