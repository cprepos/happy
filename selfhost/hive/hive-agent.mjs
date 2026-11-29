// hive-agent: the per-host half of selfhost/hive.mk (addons).
//
// It runs on one host with that host's own node and credentials, piped in
// over ssh as `node --input-type=module - <command> [args]`, so nothing is
// installed on the host to read its state. It never prints a token or a key.
//
//   status                 JSON: daemon pid/path/snapshot, machine row, chats (idle/busy)
//   render                 (on the hive) reads status JSON lines on stdin, prints the table
//   relaunch --confirm     SIGTERM idle chats that run older code, then resume them in place
//                          through this machine's resume-happy-session RPC
//
// Busy/idle comes from the session keep-alives (every 2 s, `thinking`), which the
// server only relays as ephemeral events to user-scoped sockets: the agent opens
// one with the host's own token and listens for HIVE_LISTEN_MS.
//
// Resume keys: resume-happy-session needs no key in the request when the daemon
// already holds the session's data key. It does for every chat that ever
// reported in (sessions.json, written by the daemon's session webhook), so the
// request is just {sessionId, model, permissionMode}, encrypted with this
// machine's own machineKey (access.key) like any machine RPC. A chat missing
// from sessions.json is skipped: its data key is sealed to the account's
// content key, which only the phone holds, so no host can supply the fallback.

import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createRequire } from 'node:module';
import { execFileSync } from 'node:child_process';
import { createCipheriv, createDecipheriv, randomBytes } from 'node:crypto';

const HOME = os.homedir();
const HAPPY_HOME = (process.env.HAPPY_HOME_DIR || path.join(HOME, '.happy')).replace(/^~(?=$|\/)/, HOME);
const LISTEN_MS = Number(process.env.HIVE_LISTEN_MS || 6000);
const PROTECT = (process.env.HIVE_PROTECT || '').split(/[ ,]+/).filter(Boolean);
const CHAT_RE = /\/packages\/happy-cli\/dist\/index\.mjs\s/;

const readJson = (p) => { try { return JSON.parse(fs.readFileSync(p, 'utf8')); } catch { return null; } };
const realpath = (p) => { try { return fs.realpathSync(p); } catch { return null; } };
const isAlive = (pid) => { try { process.kill(pid, 0); return true; } catch (e) { return e.code === 'EPERM'; } };

function processTable() {
  // pid, start time (seconds since epoch where possible) and args for every process of this user.
  const out = execFileSync('ps', ['-o', 'pid=,lstart=,args=', '-u', String(process.getuid())], { encoding: 'utf8', maxBuffer: 32 << 20 });
  return out.split('\n').filter(Boolean).map((line) => {
    const m = line.trim().match(/^(\d+)\s+(\w{3}\s+\w{3}\s+\d+\s+[\d:]+\s+\d{4})\s+(.*)$/);
    if (!m) return null;
    return { pid: Number(m[1]), startedAt: new Date(m[2]).getTime() || null, args: m[3] };
  }).filter(Boolean);
}

// .../packages/happy-cli/{dist/index.mjs,bin/happy.mjs} -> the checkout root
function codeDirOf(args) {
  const m = args.match(/(\S+)\/packages\/happy-cli\/(?:dist\/index\.mjs|bin\/happy\.mjs)/);
  return m ? m[1] : null;
}

function argValue(args, flag) {
  const m = args.match(new RegExp(`(?:^|\\s)${flag}\\s+(\\S+)`));
  return m ? m[1] : undefined;
}

function stampOf(codeDir) {
  if (!codeDir) return null;
  const resolved = realpath(codeDir);
  if (!resolved) return { real: null, id: null, builtAt: null, bundleMtime: null };
  const real = resolved;
  const stamp = readJson(path.join(real, 'packages/happy-cli/dist/hive-stamp.json'));
  let bundleMtime = null;
  try { bundleMtime = fs.statSync(path.join(real, 'packages/happy-cli/dist/index.mjs')).mtimeMs; } catch {}
  return { real, id: stamp?.id ?? null, builtAt: stamp?.builtAt ?? null, bundleMtime };
}

function credentials() {
  const c = readJson(path.join(HAPPY_HOME, 'access.key'));
  if (!c?.token) return null;
  if (c.encryption?.machineKey) return { token: c.token, variant: 'dataKey', key: Buffer.from(c.encryption.machineKey, 'base64') };
  return { token: c.token, variant: 'legacy', key: null };
}

function settings() {
  const s = readJson(path.join(HAPPY_HOME, 'settings.json')) || {};
  return { serverUrl: (process.env.HAPPY_SERVER_URL || s.serverUrl || '').replace(/\/+$/, ''), machineId: s.machineId || null };
}

// Same bundle as encryptWithDataKey in packages/happy-cli/src/api/encryption.ts:
// version(1)=0 + nonce(12) + ciphertext + tag(16).
function seal(key, data) {
  const nonce = randomBytes(12);
  const c = createCipheriv('aes-256-gcm', key, nonce);
  const ct = Buffer.concat([c.update(Buffer.from(JSON.stringify(data))), c.final()]);
  return Buffer.concat([Buffer.from([0]), nonce, ct, c.getAuthTag()]).toString('base64');
}
function open(key, b64) {
  const b = Buffer.from(b64, 'base64');
  if (b[0] !== 0) return null;
  const d = createDecipheriv('aes-256-gcm', key, b.subarray(1, 13));
  d.setAuthTag(b.subarray(b.length - 16));
  return JSON.parse(Buffer.concat([d.update(b.subarray(13, b.length - 16)), d.final()]).toString('utf8'));
}

function requireFrom(codeDir) {
  return createRequire(path.join(codeDir, 'packages/happy-cli/package.json'));
}

async function userSocket(codeDir, serverUrl, token) {
  const { io } = requireFrom(codeDir)('socket.io-client');
  const socket = io(serverUrl, {
    transports: ['websocket'], path: '/v1/updates', reconnection: false, timeout: 10000,
    auth: { token, clientType: 'user-scoped', happyClient: 'hive-agent' },
  });
  await new Promise((resolve, reject) => {
    socket.once('connect', resolve);
    socket.once('connect_error', (e) => reject(new Error(`socket: ${e.message}`)));
  });
  return socket;
}

// sessionId -> thinking, from the keep-alives seen during `ms`.
function listenActivity(socket, ms) {
  const seen = new Map();
  const onEph = (p) => { if (p?.type === 'activity' && p.id) seen.set(p.id, seen.get(p.id) || !!p.thinking); };
  socket.on('ephemeral', onEph);
  return new Promise((r) => setTimeout(() => { socket.off('ephemeral', onEph); r(seen); }, ms));
}

async function machineRow(serverUrl, token, machineId) {
  try {
    const res = await fetch(`${serverUrl}/v1/machines`, { headers: { Authorization: `Bearer ${token}` }, signal: AbortSignal.timeout(10000) });
    if (!res.ok) return { error: `HTTP ${res.status}` };
    const rows = await res.json();
    const list = Array.isArray(rows) ? rows : rows.machines || [];
    const row = list.find((m) => m.id === machineId);
    return row ? { active: !!row.active, activeAt: row.activeAt ?? null } : { error: 'no row for this machineId' };
  } catch (e) { return { error: e.message }; }
}

async function collect({ listen = true } = {}) {
  const procs = processTable();
  const state = readJson(path.join(HAPPY_HOME, 'daemon.control.json')) || readJson(path.join(HAPPY_HOME, 'daemon.state.json'));
  const daemonProcs = procs.filter((p) => /\sdaemon start-sync\b/.test(p.args) && codeDirOf(p.args));
  // The daemon is the pid in its state file; on macOS launchd's job is a bin/happy.mjs wrapper around it.
  const daemon = daemonProcs.find((p) => p.pid === state?.pid) || daemonProcs.find((p) => /dist\/index\.mjs/.test(p.args)) || daemonProcs[0] || null;
  const daemonCode = daemon ? codeDirOf(daemon.args) : null;
  const daemonStamp = stampOf(daemonCode);
  const persisted = readJson(path.join(HAPPY_HOME, 'sessions.json'))?.sessions || {};
  const byPid = new Map();
  for (const [sid, s] of Object.entries(persisted)) if (s?.metadata?.hostPid) byPid.set(s.metadata.hostPid, sid);

  const chats = procs.filter((p) => CHAT_RE.test(p.args + ' ') && !/index\.mjs\s+daemon\s/.test(p.args)).map((p) => {
    const sid = byPid.get(p.pid) || null;
    const meta = sid ? persisted[sid].metadata : {};
    const code = codeDirOf(p.args);
    return {
      pid: p.pid, sessionId: sid, flavor: meta.flavor || (p.args.match(/index\.mjs\s+(\w+)/) || [])[1] || null,
      agentSessionId: meta.claudeSessionId || meta.codexThreadId || argValue(p.args, '--resume') || null,
      model: argValue(p.args, '--model'), permissionMode: argValue(p.args, '--permission-mode'),
      path: meta.path || null, codeDir: code, codeReal: realpath(code) || code,
      hasKey: !!(sid && persisted[sid].encryptionKey), startedAt: p.startedAt,
    };
  });

  const { serverUrl, machineId } = settings();
  const cred = credentials();
  const out = {
    host: os.hostname(), user: os.userInfo().username, os: process.platform, node: process.execPath, nodeVersion: process.version,
    machineId, serverUrl, credentialVariant: cred?.variant ?? null,
    daemon: daemon ? { pid: daemon.pid, startedAt: daemon.startedAt, codeDir: daemonCode, ...daemonStamp,
      bundleNewerThanDaemon: !!(daemonStamp?.bundleMtime && daemon.startedAt && daemonStamp.bundleMtime > daemon.startedAt + 1000) } : null,
    hiveCurrent: stampOf(path.join(HOME, 'happy-hive/current')),
    machine: null, chats, listenError: null,
  };
  if (cred && serverUrl && machineId) out.machine = await machineRow(serverUrl, cred.token, machineId);
  if (listen && cred && serverUrl && daemonCode) {
    try {
      const socket = await userSocket(daemonCode, serverUrl, cred.token);
      const seen = await listenActivity(socket, LISTEN_MS);
      socket.close();
      for (const c of chats) c.state = !c.sessionId ? 'unknown' : !seen.has(c.sessionId) ? 'silent' : seen.get(c.sessionId) ? 'busy' : 'idle';
    } catch (e) { out.listenError = e.message; }
  }
  return out;
}

function isProtected(c) {
  return PROTECT.some((p) => p && (c.sessionId === p || c.agentSessionId === p || (c.agentSessionId || '').startsWith(p)));
}

function render(lines) {
  const rows = lines.map((l) => { try { return JSON.parse(l); } catch { return null; } }).filter(Boolean);
  const hive = rows.find((r) => r.role === 'hive');
  const hiveId = process.env.HIVE_SNAPSHOT_ID || hive?.daemon?.id || null;
  const pad = (s, n) => String(s ?? '-').padEnd(n).slice(0, Math.max(n, String(s ?? '-').length));
  console.log(`hive snapshot (rolled out): ${hiveId || 'none'}${process.env.HIVE_SNAPSHOT_NOTE ? '  ' + process.env.HIVE_SNAPSHOT_NOTE : ''}`);
  console.log('');
  console.log([pad('NODE', 9), pad('OS', 7), pad('DAEMON PID', 11), pad('ONLINE', 7), pad('RUNNING SNAPSHOT', 27), pad('VS HIVE', 9), pad('~/happy-hive/current', 27), 'DAEMON PATH'].join(' '));
  for (const r of rows) {
    if (r.error) { console.log(`${pad(r.node, 9)} unreachable: ${r.error}`); continue; }
    const d = r.daemon;
    const running = d ? (d.id || 'unstamped') : 'no daemon';
    const vs = !d ? '-' : !hiveId ? '?' : d.id === hiveId ? 'same' : 'differs';
    const online = r.machine?.error ? 'err' : r.machine ? (r.machine.active ? 'yes' : 'no') : '?';
    const cur = !r.hiveCurrent?.real ? '-' : (r.hiveCurrent.id || 'unstamped');
    console.log([pad(r.node, 9), pad(r.os, 7), pad(d?.pid, 11), pad(online, 7), pad(running, 27), pad(vs, 9), pad(cur, 27), (d?.codeDir || '-') + (d && d.real && d.real !== d.codeDir ? ` -> ${d.real}` : '') + (d?.bundleNewerThanDaemon ? '  (bundle newer than daemon: pending self-restart)' : '')].join(' '));
  }
  console.log('');
  console.log([pad('NODE', 9), pad('PID', 8), pad('STATE', 8), pad('FLAVOR', 9), pad('HAPPY SESSION', 38), pad('AGENT SESSION', 38), pad('CODE', 8), 'FOLDER'].join(' '));
  for (const r of rows) {
    if (r.error) continue;
    if (r.listenError) console.log(`${pad(r.node, 9)} (busy/idle unknown: ${r.listenError})`);
    for (const c of r.chats) {
      const code = !r.daemon ? '?' : c.codeReal === r.daemon.real ? 'daemon' : 'older';
      const state = (c.state || 'unknown') + (isProtected(c) ? '*' : '');
      console.log([pad(r.node, 9), pad(c.pid, 8), pad(state, 8), pad(c.flavor, 9), pad(c.sessionId, 38), pad(c.agentSessionId, 38), pad(code, 8), c.path || '-'].join(' '));
    }
  }
  console.log('');
  console.log('STATE: idle/busy from the 2 s keep-alives seen in the listen window; silent = none seen; * = protected, never relaunched.');
  console.log('CODE: daemon = same code dir as the running daemon; older = a code dir the daemon no longer runs.');
}

async function rpc(socket, machineId, key, method, params) {
  const res = await socket.timeout(60000).emitWithAck('rpc-call', { method: `${machineId}:${method}`, params: seal(key, params) });
  if (!res?.ok) throw new Error(res?.error || 'rpc failed');
  const body = open(key, res.result);
  if (body && body.error) throw new Error(body.error);
  return body;
}

async function waitExit(pid, ms) {
  const end = Date.now() + ms;
  while (Date.now() < end) { if (!isAlive(pid)) return true; await new Promise((r) => setTimeout(r, 250)); }
  return !isAlive(pid);
}

async function relaunch(argv) {
  const confirm = argv.includes('--confirm');
  const all = argv.includes('--all');
  const s = await collect();
  const cred = credentials();
  const say = (m) => console.log(`[${s.host}] ${m}`);
  if (!s.daemon) { say('no daemon running: nothing to resume into'); process.exit(1); }
  if (!cred || cred.variant !== 'dataKey') { say('this host has no dataKey machine credentials; refusing'); process.exit(1); }
  if (s.listenError) { say(`cannot tell idle from busy (${s.listenError}); refusing`); process.exit(1); }
  const current = s.hiveCurrent?.real;
  if (!all && (!current || s.daemon.real !== current)) {
    say(`the daemon runs ${s.daemon.real}, not ~/happy-hive/current (${current || 'missing'}): repoint it first (make hive-repoint), or pass HIVE_RELAUNCH_ALL=1`);
    process.exit(1);
  }
  const plan = [];
  for (const c of s.chats) {
    const why = isProtected(c) ? 'protected'
      : !c.sessionId ? 'no happy session for this pid in sessions.json'
      : !c.hasKey ? 'no persisted session key (only the phone could supply it)'
      : c.state !== 'idle' ? `not idle (${c.state})`
      : !all && c.codeReal === s.daemon.real ? 'already runs the daemon\'s code'
      : null;
    plan.push({ c, why });
  }
  for (const { c, why } of plan) say(`${why ? 'skip    ' : 'relaunch'} pid ${c.pid} ${c.sessionId || '-'} (${c.flavor || '?'}, agent ${c.agentSessionId || '-'})${why ? ': ' + why : ''}`);
  const todo = plan.filter((p) => !p.why).map((p) => p.c);
  if (!confirm) { say(`plan only: ${todo.length} chat(s) would be relaunched (needs --confirm)`); return; }
  if (!todo.length) return;
  const socket = await userSocket(s.daemon.real, s.serverUrl, cred.token);
  let failed = 0;
  for (const c of todo) {
    // Re-check right before the signal: a chat may have picked up a turn since the first window.
    const seen = await listenActivity(socket, 4500);
    if (seen.get(c.sessionId) !== false) { say(`skip pid ${c.pid}: no longer idle (${seen.has(c.sessionId) ? 'busy' : 'silent'})`); continue; }
    say(`SIGTERM pid ${c.pid} (${c.sessionId})`);
    try { process.kill(c.pid, 'SIGTERM'); } catch (e) { say(`  signal failed: ${e.message}`); failed++; continue; }
    if (!(await waitExit(c.pid, 30000))) { say(`  pid ${c.pid} still alive after 30 s; not resuming (resume would refuse while it runs)`); failed++; continue; }
    try {
      const params = { sessionId: c.sessionId };
      if (c.model) params.model = c.model;
      if (c.permissionMode) params.permissionMode = c.permissionMode;
      const r = await rpc(socket, s.machineId, cred.key, 'resume-happy-session', params);
      say(`  resume-happy-session -> ${r?.type || JSON.stringify(r)}`);
      if (r?.type !== 'success') failed++;
    } catch (e) { say(`  resume-happy-session failed: ${e.message}`); failed++; }
  }
  socket.close();
  process.exit(failed ? 1 : 0);
}

const [cmd, ...rest] = process.argv.slice(2);
if (cmd === 'status') {
  const s = await collect();
  s.node = process.env.HIVE_NODE_NAME || s.host;
  s.role = process.env.HIVE_ROLE || 'node';
  console.log(JSON.stringify(s));
  process.exit(0);
} else if (cmd === 'render') {
  render(fs.readFileSync(0, 'utf8').split('\n').filter(Boolean));
} else if (cmd === 'relaunch') {
  await relaunch(rest);
} else {
  console.error('usage: hive-agent.mjs status|render|relaunch [--confirm] [--all]');
  process.exit(2);
}
