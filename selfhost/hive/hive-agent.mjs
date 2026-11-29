// hive-agent: the per-host half of selfhost/hive.mk (addons).
//
// It runs on one host with that host's own node and credentials, piped in
// over ssh as `node --input-type=module - <command> [args]`, so nothing is
// installed on the host to read its state. It never prints a token or a key.
//
//   status                 JSON: daemon pid/path/snapshot, machine row, chats (idle/busy)
//   render                 (on the hive) reads status JSON lines on stdin, prints the table
//   relaunch --confirm     SIGTERM idle chats that run older code, then resume them in place
//                          through this machine's resume-happy-session RPC. --expect-id ID: the
//                          snapshot the chats should end up on; a plan (no --confirm) then counts
//                          every chat not on that stamp as older, ahead of the build and repoint
//                          (dry runs), and a real run refuses unless the daemon runs it.
//                          The calling chats (HIVE_SELF_PIDS, plus any chat in this process's
//                          own ancestry) are left for relaunch-self.
//   relaunch-self --pids P,Q --confirm
//                          the calling chats, last: wait until each one is idle (its own
//                          background work does not count), then SIGTERM and resume it.
//                          Meant to run detached (setsid) from a job that has finished.
//   online --timeout S     wait for this machine's keep-alive through the server (reconnect check)
//
// Busy also covers background work: a chat whose process tree holds anything but
// the agent itself and long-lived helpers (MCP servers, caffeinate, happy-capability)
// is busy (make, ssh, xcodebuild, a tail of a run log, pnpm, vitest, cargo...),
// whatever its keep-alive says.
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
const NODE_NAME = process.env.HIVE_NODE_NAME || os.hostname().split('.')[0];
const SELF_PIDS = (process.env.HIVE_SELF_PIDS || '').split(/[ ,]+/).filter(Boolean).map(Number);
// Long-lived helpers under a chat that do not make it busy (their whole subtree is skipped).
const HELPER_RE = /mcp|(^|\/)caffeinate(\s|$)|happy-capability/i;
// The agent a chat runs (its direct child); its own children are what is judged.
const AGENT_RE = /(^|\/)(claude|codex|gemini|opencode|qwen)(\s|$)|claude-agent-sdk|(^|\s)\S*node\S*\s+\S*(codex|gemini|opencode)\S*/;

const readJson = (p) => { try { return JSON.parse(fs.readFileSync(p, 'utf8')); } catch { return null; } };
const realpath = (p) => { try { return fs.realpathSync(p); } catch { return null; } };
const isAlive = (pid) => { try { process.kill(pid, 0); return true; } catch (e) { return e.code === 'EPERM'; } };

function processTable() {
  // pid, start time (seconds since epoch where possible) and args for every process of this user.
  const out = execFileSync('ps', ['-o', 'pid=,ppid=,lstart=,args=', '-u', String(process.getuid())], { encoding: 'utf8', maxBuffer: 32 << 20 });
  return out.split('\n').filter(Boolean).map((line) => {
    const m = line.trim().match(/^(\d+)\s+(\d+)\s+(\w{3}\s+\w{3}\s+\d+\s+[\d:]+\s+\d{4})\s+(.*)$/);
    if (!m) return null;
    return { pid: Number(m[1]), ppid: Number(m[2]), startedAt: new Date(m[3]).getTime() || null, args: m[4] };
  }).filter(Boolean);
}

// This process's ancestors (pids), from ps (works on Linux and macOS, any owner).
function ancestors() {
  const seen = new Set();
  let pid = process.pid;
  for (let i = 0; i < 64 && pid > 1; i++) {
    let ppid;
    try { ppid = Number(execFileSync('ps', ['-o', 'ppid=', '-p', String(pid)], { encoding: 'utf8' }).trim()); } catch { break; }
    if (!ppid || seen.has(ppid)) break;
    seen.add(ppid);
    pid = ppid;
  }
  return seen;
}

// What in a chat's process tree is work in progress: everything but the agent and long-lived helpers.
function backgroundWork(chatPid, procs, skip) {
  const kids = new Map();
  for (const p of procs) { if (!kids.has(p.ppid)) kids.set(p.ppid, []); kids.get(p.ppid).push(p); }
  const work = [];
  const walk = (pid, depth) => {
    for (const k of kids.get(pid) || []) {
      if (skip.has(k.pid)) continue;
      if (HELPER_RE.test(k.args)) continue;
      if (depth === 0 && AGENT_RE.test(k.args)) { walk(k.pid, 1); continue; }
      work.push(k);
      walk(k.pid, depth + 1);
    }
  };
  walk(chatPid, 0);
  return work;
}

const shortCmd = (args) => {
  const parts = args.split(/\s+/);
  const bin = path.basename(parts[0] || '');
  // `bash -c <long snapshot prelude>... eval '<cmd>'`: show the command, not the prelude.
  const ev = args.match(/eval '([^']{1,80})/);
  if (/^(ba|z)?sh$/.test(bin) && ev) return `${bin}: ${ev[1].trim()}`;
  return parts.slice(0, 4).map((x, i) => (i === 0 ? bin : x)).join(' ').slice(0, 80);
};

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
  const mine = ancestors();
  mine.add(process.pid);
  const selfPids = new Set([...SELF_PIDS, ...mine]);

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
      self: selfPids.has(p.pid),
      work: backgroundWork(p.pid, procs, mine).map((w) => `${w.pid} ${shortCmd(w.args)}`),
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
      for (const c of chats) {
        c.keepAlive = !c.sessionId ? 'unknown' : !seen.has(c.sessionId) ? 'silent' : seen.get(c.sessionId) ? 'busy' : 'idle';
        c.state = c.keepAlive === 'idle' && c.work.length ? 'busy' : c.keepAlive;
      }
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
      const state = (c.state || 'unknown') + (isProtected(c) ? '*' : '') + (c.self ? '^' : '');
      console.log([pad(r.node, 9), pad(c.pid, 8), pad(state, 8), pad(c.flavor, 9), pad(c.sessionId, 38), pad(c.agentSessionId, 38), pad(code, 8), c.path || '-'].join(' '));
      if (c.work?.length) console.log(`${' '.repeat(19)}background: ${c.work.slice(0, 4).join('; ')}${c.work.length > 4 ? `; +${c.work.length - 4} more` : ''}`);
      if (!c.hasKey && c.sessionId) console.log(`${' '.repeat(19)}no saved session key in sessions.json: a relaunch needs a phone Resume`);
    }
  }
  console.log('');
  console.log('STATE: idle/busy from the 2 s keep-alives seen in the listen window, and busy when the chat has background');
  console.log('       work (anything but the agent and MCP/helper processes); silent = no keep-alive seen;');
  console.log('       * = protected (HIVE_PROTECT), never relaunched; ^ = the calling chat (relaunched last, SELF=1).');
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

const result = (r) => console.log('@@hive-result ' + JSON.stringify({ node: NODE_NAME, ...r }));
const flagValue = (argv, f) => { const i = argv.indexOf(f); return i >= 0 ? argv[i + 1] : undefined; };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function resumeParams(c) {
  const params = { sessionId: c.sessionId };
  if (c.model) params.model = c.model;
  if (c.permissionMode) params.permissionMode = c.permissionMode;
  return params;
}

// SIGTERM, wait for the exit, then resume the chat in place through this machine's daemon.
async function cycle(socket, s, cred, c, say) {
  say(`SIGTERM pid ${c.pid} (${c.sessionId})`);
  try { process.kill(c.pid, 'SIGTERM'); } catch (e) { say(`  signal failed: ${e.message}`); return `signal failed: ${e.message}`; }
  if (!(await waitExit(c.pid, 30000))) { say(`  pid ${c.pid} still alive after 30 s; not resuming (resume would refuse while it runs)`); return 'still alive 30 s after SIGTERM'; }
  try {
    const r = await rpc(socket, s.machineId, cred.key, 'resume-happy-session', resumeParams(c));
    say(`  resume-happy-session -> ${r?.type || JSON.stringify(r)}`);
    return r?.type === 'success' ? null : `resume answered ${r?.type || JSON.stringify(r)}`;
  } catch (e) { say(`  resume-happy-session failed: ${e.message}`); return `resume failed: ${e.message}`; }
}

async function relaunch(argv) {
  const confirm = argv.includes('--confirm');
  const all = argv.includes('--all');
  const expectId = flagValue(argv, '--expect-id');
  const selfOn = !argv.includes('--no-self');
  const s = await collect();
  const cred = credentials();
  const say = (m) => console.log(`[${NODE_NAME}] ${m}`);
  if (!s.daemon) { say('no daemon running: nothing to resume into'); process.exit(1); }
  if (!cred || cred.variant !== 'dataKey') { say('this host has no dataKey machine credentials; refusing'); process.exit(1); }
  if (s.listenError) { say(`cannot tell idle from busy (${s.listenError}); refusing`); process.exit(1); }
  const current = s.hiveCurrent?.real;
  // Planning ahead (a dry run before the build and repoint): judge chats by the expected stamp.
  const ahead = !!expectId && !confirm && s.daemon.id !== expectId;
  if (confirm && expectId && s.daemon.id !== expectId) {
    say(`the daemon runs ${s.daemon.id || 'an unstamped build'}, not the expected ${expectId}; refusing`);
    process.exit(1);
  }
  if (ahead) say(`planning ahead: the daemon runs ${s.daemon.id || 'unstamped'} (${s.daemon.real}) now and will run ${expectId} from ~/happy-hive/current`);
  if (!all && !ahead && (!current || s.daemon.real !== current)) {
    say(`the daemon runs ${s.daemon.real}, not ~/happy-hive/current (${current || 'missing'}): repoint it first (make hive-repoint), or pass HIVE_RELAUNCH_ALL=1`);
    process.exit(1);
  }
  const onTarget = (c) => (ahead ? stampOf(c.codeReal)?.id === expectId : c.codeReal === s.daemon.real);
  const plan = [];
  for (const c of s.chats) {
    const why = isProtected(c) ? 'protected (HIVE_PROTECT)'
      : c.self ? (selfOn ? 'SELF' : 'the calling chat, and SELF=0')
      : !c.sessionId ? 'no happy session for this pid in sessions.json (needs a phone Resume)'
      : !c.hasKey ? 'no saved session key in sessions.json (needs a phone Resume)'
      : c.state !== 'idle' ? `not idle: ${c.keepAlive !== 'idle' ? `keep-alive ${c.keepAlive}` : `background work: ${c.work.slice(0, 3).join('; ')}`}`
      : !all && onTarget(c) ? 'already runs the daemon\'s code'
      : null;
    plan.push({ c, why });
  }
  const line = (c) => `pid ${c.pid} ${c.sessionId || '-'} (${c.flavor || '?'}, agent ${c.agentSessionId || '-'}, ${c.path || '-'})`;
  for (const { c, why } of plan) {
    if (why === 'SELF') { say(`last    ${line(c)}: the calling chat, relaunched at the very end by a detached helper`); continue; }
    say(`${why ? 'skip    ' : 'relaunch'} ${line(c)}${why ? ': ' + why : ''}`);
    if (why || !confirm) result({ pid: c.pid, sessionId: c.sessionId, path: c.path, action: why ? 'skipped' : 'would-relaunch', reason: why });
  }
  const selfChats = plan.filter((p) => p.why === 'SELF').map((p) => p.c);
  if (selfChats.length) console.log('@@hive-self ' + JSON.stringify({ node: NODE_NAME, pids: selfChats.map((c) => c.pid), sessions: selfChats.map((c) => c.sessionId) }));
  const todo = plan.filter((p) => !p.why).map((p) => p.c);
  if (!confirm) { say(`plan only: ${todo.length} chat(s) would be relaunched now${selfChats.length ? `, ${selfChats.length} calling chat(s) last` : ''}`); return; }
  if (!todo.length) return;
  const socket = await userSocket(s.daemon.real, s.serverUrl, cred.token);
  let failed = 0;
  for (const c of todo) {
    // Re-check right before the signal: a chat may have picked up a turn or started work since.
    const seen = await listenActivity(socket, 4500);
    const work = backgroundWork(c.pid, processTable(), new Set([process.pid, ...ancestors()]));
    if (seen.get(c.sessionId) !== false || work.length) {
      const why = work.length ? `background work started: ${shortCmd(work[0].args)}` : `no longer idle (${seen.has(c.sessionId) ? 'busy' : 'silent'})`;
      say(`skip pid ${c.pid}: ${why}`);
      result({ pid: c.pid, sessionId: c.sessionId, path: c.path, action: 'skipped', reason: why });
      continue;
    }
    const err = await cycle(socket, s, cred, c, say);
    result({ pid: c.pid, sessionId: c.sessionId, path: c.path, action: err ? 'failed' : 'relaunched', reason: err });
    if (err) failed++;
  }
  socket.close();
  process.exit(failed ? 1 : 0);
}

// The calling chats, last. Runs detached after the job that planned it has ended: the
// chat's own busy state (it just ran that job) is expected, so it waits for the turn to
// end, up to HIVE_SELF_IDLE_WAIT seconds, and then relaunches it either way.
async function relaunchSelf(argv) {
  const confirm = argv.includes('--confirm');
  const pids = (flagValue(argv, '--pids') || '').split(',').filter(Boolean).map(Number);
  const say = (m) => console.log(`[${NODE_NAME} ${new Date().toISOString()}] ${m}`);
  const idleWait = Number(process.env.HIVE_SELF_IDLE_WAIT || 300) * 1000;
  const delay = Number(process.env.HIVE_SELF_DELAY || 5) * 1000;
  if (!pids.length) { say('no calling chats given'); return; }
  if (confirm) { say(`waiting ${delay / 1000} s for the caller to finish printing`); await sleep(delay); }
  const s = await collect({ listen: false });
  const cred = credentials();
  if (!s.daemon) { say('no daemon running: nothing to resume into'); process.exit(1); }
  if (!cred || cred.variant !== 'dataKey') { say('this host has no dataKey machine credentials; refusing'); process.exit(1); }
  const chats = pids.map((pid) => s.chats.find((c) => c.pid === pid) || { pid, gone: true });
  let failed = 0;
  const socket = confirm ? await userSocket(s.daemon.real, s.serverUrl, cred.token) : null;
  for (const c of chats) {
    const why = c.gone ? 'no such chat process any more'
      : isProtected(c) ? 'protected (HIVE_PROTECT)'
      : !c.sessionId ? 'no happy session for this pid in sessions.json (needs a phone Resume)'
      : !c.hasKey ? 'no saved session key in sessions.json (needs a phone Resume)'
      : null;
    if (why) { say(`skip pid ${c.pid}: ${why}`); result({ pid: c.pid, sessionId: c.sessionId, action: 'skipped', reason: why, self: true }); continue; }
    if (!confirm) {
      say(`would relaunch pid ${c.pid} ${c.sessionId} (agent ${c.agentSessionId || '-'}) last: wait for its turn to end (up to ${idleWait / 1000} s), SIGTERM, resume-happy-session`);
      result({ pid: c.pid, sessionId: c.sessionId, path: c.path, action: 'would-relaunch-last', self: true });
      continue;
    }
    const end = Date.now() + idleWait;
    let idle = false;
    while (Date.now() < end) {
      const seen = await listenActivity(socket, 4500);
      if (seen.get(c.sessionId) === false) { idle = true; break; }
    }
    say(idle ? `pid ${c.pid} is idle` : `pid ${c.pid} still not idle after ${idleWait / 1000} s; relaunching it anyway`);
    const err = await cycle(socket, s, cred, c, say);
    result({ pid: c.pid, sessionId: c.sessionId, path: c.path, action: err ? 'failed' : 'relaunched', reason: err, self: true });
    if (err) failed++;
  }
  socket?.close();
  process.exit(failed ? 1 : 0);
}

// Reconnect check: wait for this machine's own keep-alive (machine-alive, every 20 s) to come
// back through the server as an ephemeral machine-activity event.
async function online(argv) {
  const timeout = Number(flagValue(argv, '--timeout') || 90) * 1000;
  const s = await collect({ listen: false });
  const cred = credentials();
  const say = (m) => console.log(`[${NODE_NAME}] ${m}`);
  if (!s.daemon || !cred || !s.serverUrl || !s.machineId) { say('no daemon, credentials or machine id'); process.exit(1); }
  const t0 = Date.now();
  let socket = null;
  while (!socket && Date.now() - t0 < timeout) {
    try { socket = await userSocket(s.daemon.real, s.serverUrl, cred.token); } catch { await sleep(3000); }
  }
  if (!socket) { say(`server unreachable for ${timeout / 1000} s`); process.exit(1); }
  const ok = await new Promise((resolve) => {
    const timer = setTimeout(() => resolve(false), Math.max(1000, timeout - (Date.now() - t0)));
    socket.on('ephemeral', (p) => { if (p?.type === 'machine-activity' && p.id === s.machineId) { clearTimeout(timer); resolve(true); } });
  });
  socket.close();
  say(ok ? `daemon pid ${s.daemon.pid} reconnected: keep-alive seen after ${Math.round((Date.now() - t0) / 1000)} s` : `no keep-alive from this machine's daemon within ${timeout / 1000} s`);
  process.exit(ok ? 0 : 1);
}

const [cmd, ...rest] = process.argv.slice(2);
if (cmd === 'status') {
  const s = await collect();
  s.node = NODE_NAME;
  s.role = process.env.HIVE_ROLE || 'node';
  console.log(JSON.stringify(s));
  process.exit(0);
} else if (cmd === 'render') {
  render(fs.readFileSync(0, 'utf8').split('\n').filter(Boolean));
} else if (cmd === 'relaunch') {
  await relaunch(rest);
} else if (cmd === 'relaunch-self') {
  await relaunchSelf(rest);
} else if (cmd === 'online') {
  await online(rest);
} else {
  console.error('usage: hive-agent.mjs status|render|relaunch [--confirm] [--all] [--assume-repointed] [--no-self]|relaunch-self --pids P,Q [--confirm]|online [--timeout S]');
  process.exit(2);
}
