#!/usr/bin/env node
// Probe the LAN gateway the way a harness does (make hive-services / hive-ready on a node): spawn
// the installed mcp-gateway-client.mjs for each endpoint, then initialize and tools/list through
// it. No chat identity is passed, so no tool is called and no chat is touched. The gateway key is
// read by the client from its key file and never printed.
//
//   node probe.mjs <mcp-gateway-client.mjs> [gateway base, default http://192.168.2.72:8904]
//
// One line per endpoint: "<name> ok <n> tools" or "<name> FAIL <why>". Exit 0 when every endpoint
// lists its own tool (browser: browser_observe, vault: vault_list), else 1.
import { spawn } from 'node:child_process';

const [client, base = 'http://192.168.2.72:8904'] = process.argv.slice(2);
if (!client) { process.stdout.write('usage: probe.mjs <mcp-gateway-client.mjs> [gateway base]\n'); process.exit(2); }
const ENDPOINTS = [['browser', 'browser_observe'], ['vault', 'vault_list']];
const IDENT = /^(CLAUDE_CODE_SESSION_ID|CLAUDE_SESSION_ID|CODEX_.*SESSION.*|HAPPY_[A-Z_]*(SESSION|CHAT|THREAD)[A-Z_]*|BROWSER_CHAT_ID)$/;
const env = Object.fromEntries(Object.entries(process.env).filter(([k]) => !IDENT.test(k)));

function probe(name, tool) {
    return new Promise((resolve) => {
        const child = spawn(process.execPath, [client, '--url', `${base}/${name}/mcp`], { env, stdio: ['pipe', 'pipe', 'pipe'] });
        let buf = '', err = '', done = false;
        const finish = (ok, s) => { if (done) return; done = true; clearTimeout(timer); child.kill(); resolve({ ok, line: `${name} ${ok ? 'ok' : 'FAIL'} ${s}` }); };
        const timer = setTimeout(() => finish(false, `no tools/list answer within 30 s${err ? ` (${err.trim().split('\n').pop().slice(0, 160)})` : ''}`), 30_000);
        const send = (m) => child.stdin.write(JSON.stringify(m) + '\n');
        child.stderr.on('data', (d) => { err = (err + d).slice(-2000); });
        child.on('exit', (code) => finish(false, `the client exited (${code})${err ? `: ${err.trim().split('\n').pop().slice(0, 160)}` : ''}`));
        child.stdout.on('data', (d) => {
            buf += d;
            let i;
            while ((i = buf.indexOf('\n')) >= 0) {
                const line = buf.slice(0, i); buf = buf.slice(i + 1);
                let m; try { m = JSON.parse(line); } catch { continue; }
                if (m.id === 1) {
                    if (m.error) return finish(false, `initialize: ${String(m.error.message).slice(0, 160)}`);
                    send({ jsonrpc: '2.0', method: 'notifications/initialized' });
                    send({ jsonrpc: '2.0', id: 2, method: 'tools/list', params: {} });
                } else if (m.id === 2) {
                    if (m.error) return finish(false, `tools/list: ${String(m.error.message).slice(0, 160)}`);
                    const names = (m.result?.tools || []).map((t) => t.name);
                    return names.includes(tool) ? finish(true, `${names.length} tools`) : finish(false, `${names.length} tools, not ${tool}`);
                }
            }
        });
        send({ jsonrpc: '2.0', id: 1, method: 'initialize', params: { protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 'hive-probe', version: '1' } } });
    });
}

let ok = true;
for (const [name, tool] of ENDPOINTS) {
    const r = await probe(name, tool);
    process.stdout.write(r.line + '\n');
    ok &&= r.ok;
}
process.exit(ok ? 0 : 1);
