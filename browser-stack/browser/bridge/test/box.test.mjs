// The box a link names: every link answer and every result about a session say which computer
// the browser runs on ({instance_id, host}), so the app opens it through that very computer and
// never asks which.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { mkdtempSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createBridge } from '../lib/app.mjs';
import { LinkStore } from '../lib/store.mjs';
import { boxConfig, loadConfig } from '../lib/config.mjs';
import { boxLine, boxOf, createMcpServer } from '../mcp.mjs';

const ID = 'xu3gmj87p4goav2ubm6sw1m2';
const BRIDGE_TOKEN = 'bridge-secret-token-0123456789abcdef';

test('boxConfig: a well-formed instance id and a host name, each optional, never guessed', () => {
    assert.deepEqual(boxConfig({ BOX_INSTANCE_ID: ID, BOX_HOST: 'prep-ml' }), { instance_id: ID, host: 'prep-ml' });
    assert.deepEqual(boxConfig({ BOX_INSTANCE_ID: ` ${ID}\n`, BOX_HOST: ' prep-ml ' }), { instance_id: ID, host: 'prep-ml' });
    assert.deepEqual(boxConfig({ BOX_HOST: 'prep-ml' }), { instance_id: null, host: 'prep-ml' });
    assert.deepEqual(boxConfig({ BOX_INSTANCE_ID: ID }), { instance_id: ID, host: null });
    // A malformed id is left out; the host still names the box.
    for (const bad of ['short', ID.toUpperCase(), `9${ID.slice(1)}`, `${ID}x`, `${ID.slice(0, 23)}-`]) {
        assert.deepEqual(boxConfig({ BOX_INSTANCE_ID: bad, BOX_HOST: 'h' }), { instance_id: null, host: 'h' }, bad);
    }
    assert.equal(boxConfig({}), null);
    // A container's own name is never the box: the Docker host's is.
    assert.deepEqual(boxConfig({ BOX_INSTANCE_ID: ID, BOX_HOST: '3f2a9c1b7d4e' }), { instance_id: ID, host: null });
    assert.equal(boxConfig({ BOX_HOST: 'a'.repeat(64) }), null);
    assert.equal(boxConfig({ BOX_HOST: '3F2A9C1B7D4E' }), null);
    assert.equal(boxConfig({ BOX_INSTANCE_ID: 'bad', BOX_HOST: '  ' }), null);
    assert.deepEqual(loadConfig({ BOX_INSTANCE_ID: ID, BOX_HOST: 'prep-ml' }).box, { instance_id: ID, host: 'prep-ml' });
    assert.equal(loadConfig({}).box, null, "unset, the container's own hostname is not used");
});

test('boxOf and boxLine: only well-formed parts, in the line the app reads', () => {
    assert.deepEqual(boxOf({ box: { instance_id: ID, host: 'prep-ml' } }), { instance_id: ID, host: 'prep-ml' });
    assert.deepEqual(boxOf({ box: { instance_id: 'nope', host: 'prep-ml' } }), { instance_id: null, host: 'prep-ml' });
    assert.equal(boxOf({ box: { instance_id: 'nope', host: 'a b' } }), null);
    assert.equal(boxOf({}), null);
    assert.equal(boxOf(null), null);
    assert.equal(boxLine({ instance_id: ID, host: 'prep-ml' }), `Browser box: instance_id=${ID} host=prep-ml`);
    assert.equal(boxLine({ instance_id: null, host: 'prep-ml' }), 'Browser box: host=prep-ml');
});

async function bridgeServer(box) {
    const dir = mkdtempSync(join(tmpdir(), 'bridge-box-'));
    const store = new LinkStore({ path: join(dir, 'links.json'), idleMs: 3600_000 });
    const client = {
        async getSession(id) { if (id !== 'sess1') throw Object.assign(new Error('not found'), { status: 404 }); return { id, current_url: 'https://example.com/', title: 'Example' }; },
        async requestTakeover() { return {}; },
    };
    const app = createBridge({ client, store, config: { bridgeToken: BRIDGE_TOKEN, vncPassword: 'Vnc8Pass', ...(box !== undefined ? { box } : {}) } });
    const server = createServer(app.handler);
    await new Promise((r) => server.listen(0, '127.0.0.1', r));
    const base = `http://127.0.0.1:${server.address().port}`;
    const api = async (path, body) => (await fetch(base + path, { method: 'POST', headers: { Authorization: `Bearer ${BRIDGE_TOKEN}`, 'Content-Type': 'application/json' }, body: JSON.stringify(body) })).json();
    const close = () => new Promise((r) => { app.close?.(); server.closeAllConnections?.(); server.close(r); });
    return { api, close };
}

test('bridge: /api/links and /api/takeover name the box they run on', async () => {
    const b = await bridgeServer({ instance_id: ID, host: 'prep-ml' });
    try {
        const l = await b.api('/api/links', { session_id: 'sess1' });
        assert.match(l.url, /\/live\/[0-9a-f]{32}$/, 'the link itself is unchanged');
        assert.deepEqual(l.box, { instance_id: ID, host: 'prep-ml' });
        const t = await b.api('/api/takeover', { session_id: 'sess1', reason: 'log in' });
        assert.deepEqual(t.box, { instance_id: ID, host: 'prep-ml' });
    } finally { await b.close(); }
});

test('bridge: without a box set, link answers are as before', async () => {
    const b = await bridgeServer(undefined);
    try {
        const l = await b.api('/api/links', { session_id: 'sess1' });
        assert.ok(l.url);
        assert.equal('box' in l, false);
    } finally { await b.close(); }
});

// The MCP server against a fake bridge whose link answers name `box`.
function mcpHarness(box) {
    const json = (status, body) => new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } });
    const fetchImpl = async (url) => {
        const path = new URL(url).pathname;
        if (path === '/api/state') return json(200, { status: 'watching' });
        if (path === '/api/links') return json(200, { id: 'L', url: 'http://localhost:6090/live/0123456789abcdef0123456789abcdef', status: 'watching', ...(box ? { box } : {}) });
        return json(404, { error: 'not_found' });
    };
    const tools = [{ name: 'browser.observe', inputSchema: { type: 'object', properties: { session_id: { type: 'string' } } } }];
    const upstream = {
        listTools: async () => tools,
        async callTool(name, args) {
            if (name === 'browser.get_session') return { result: { content: [{ type: 'text', text: `{"id":"${args.session_id}","status":"active"}` }] } };
            return { result: { content: [{ type: 'text', text: 'observed' }], structuredContent: { session_id: args.session_id }, isError: false } };
        },
    };
    const out = [];
    const server = createMcpServer({ bridgeUrl: 'http://127.0.0.1:1', bridgeToken: 't', write: (m) => out.push(m), fetchImpl, upstream, retryMs: 0 });
    let rid = 0;
    const call = async (name, args) => {
        const id = ++rid;
        await server.handle({ jsonrpc: '2.0', id, method: 'tools/call', params: { name, arguments: args } });
        return out.find((m) => m.id === id);
    };
    return { server, call };
}

test('mcp: a session result names the box beside its live link, in text and structured', async () => {
    const h = mcpHarness({ instance_id: ID, host: 'prep-ml' });
    await h.server.handle({ jsonrpc: '2.0', id: 0, method: 'initialize', params: {} });
    const r = await h.call('browser_observe', { session_id: 's1' });
    assert.ok(!r.result.isError, JSON.stringify(r));
    const text = r.result.content[0].text;
    assert.match(text, /^Live view of browser session s1: http:\/\/localhost:6090\/live\/[0-9a-f]{32}\n/);
    assert.match(text, new RegExp(`\\nBrowser box: instance_id=${ID} host=prep-ml\\n`));
    assert.deepEqual(r.result.structuredContent.box, { instance_id: ID, host: 'prep-ml' });
    assert.equal(r.result.content.at(-1).text, 'observed', "auto-browser's own result follows");
});

test('mcp: a bridge that names no box adds no box line', async () => {
    const h = mcpHarness(null);
    await h.server.handle({ jsonrpc: '2.0', id: 0, method: 'initialize', params: {} });
    const r = await h.call('browser_observe', { session_id: 's1' });
    assert.doesNotMatch(r.result.content[0].text, /Browser box/);
    assert.equal('box' in r.result.structuredContent, false);
});
