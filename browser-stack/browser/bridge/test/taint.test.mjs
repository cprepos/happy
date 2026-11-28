// node:test suite for POST /live/<id>/taint: the phone typed a secret from the user's own
// password manager into the live browser, so the link's current session is tainted.
import { test, beforeEach, afterEach } from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { mkdtempSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createBridge, deviceSecretTainted } from '../lib/app.mjs';
import { LinkStore } from '../lib/store.mjs';
import { refusal } from '../lib/secrets.mjs';

const BRIDGE_TOKEN = 'bridge-secret-token-0123456789abcdef';

function mockClient() {
    const sessions = new Map([
        ['sess1', { id: 'sess1', current_url: 'https://github.com/login', title: 'Sign in' }],
        ['sess2', { id: 'sess2', current_url: 'https://example.com/', title: 'Example' }],
    ]);
    const notFound = () => Object.assign(new Error('not found'), { status: 404 });
    return {
        sessions,
        async getSession(id) { if (!sessions.has(id)) throw notFound(); return sessions.get(id); },
        async share(id) { if (!sessions.has(id)) throw notFound(); return { token: 'share-tok-1', session_id: id, expires_at: Date.now() / 1000 + 86400 }; },
        async observeShared() { throw notFound(); },
        async fetchFrame() { throw notFound(); },
        async requestTakeover() { return {}; },
    };
}

let server, base, store, bridgeApp, logs;
beforeEach(async () => {
    const dir = mkdtempSync(join(tmpdir(), 'bridge-taint-test-'));
    store = new LinkStore({ path: join(dir, 'links.json') });
    logs = [];
    bridgeApp = createBridge({ client: mockClient(), store, log: (l) => logs.push(l), config: { bridgeToken: BRIDGE_TOKEN, tunnelCheckMs: 50 } });
    server = createServer(bridgeApp.handler);
    await new Promise((r) => server.listen(0, '127.0.0.1', r));
    base = `http://127.0.0.1:${server.address().port}`;
});
afterEach(() => new Promise((r) => { bridgeApp?.close(); server.closeAllConnections?.(); server.close(r); }));

const api = (path, body) => fetch(base + path, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${BRIDGE_TOKEN}` },
    body: JSON.stringify(body),
});
const link = async (sid = 'sess1') => (await api('/api/links', { session_id: sid })).json();
const taint = (id, init = {}) => fetch(`${base}/live/${id}/taint`, { method: 'POST', ...init });

test('taint: marks the link\'s current session; state says so to the phone and to the MCP server', async () => {
    const { id } = await link();
    assert.equal((await (await fetch(`${base}/live/${id}/state`)).json()).device_secret_tainted, undefined);
    assert.equal((await (await api('/api/state', { session_id: 'sess1' })).json()).device_secret_tainted, undefined);

    const r = await taint(id);
    assert.equal(r.status, 200);
    const body = await r.json();
    assert.equal(body.ok, true);
    assert.equal(body.device_secret_tainted, true);
    assert.equal(body.status, 'watching', 'tainting does not change who holds the browser');

    assert.equal((await (await fetch(`${base}/live/${id}/state`)).json()).device_secret_tainted, true);
    const st = await (await api('/api/state', { session_id: 'sess1' })).json();
    assert.equal(st.device_secret_tainted, true);
    // What the MCP server does with it: the filler's read-back refusals.
    assert.match(refusal('browser_get_html', { session_id: 'sess1' }, st.device_secret_tainted), /^Refused/);
    assert.match(refusal('browser_eval_js', { session_id: 'sess1', script: 'document.body.innerHTML' }, st.device_secret_tainted), /^Refused/);
    assert.equal(refusal('browser_get_html', { session_id: 'sess1', text_only: true }, st.device_secret_tainted), null);

    assert.equal((await taint(id)).status, 200, 'tainting twice is a no-op');
    assert.equal(logs.filter((l) => /device secret/.test(l)).length, 1);
    assert.ok(logs.every((l) => !l.includes(id)), 'logs never carry the whole link id');
});

test('taint: only that session; another link is untouched; a new session on the link starts clean', async () => {
    const a = await link('sess1');
    const b = await link('sess2');
    await taint(a.id);
    assert.equal((await (await api('/api/state', { session_id: 'sess2' })).json()).device_secret_tainted, undefined);
    assert.equal((await (await fetch(`${base}/live/${b.id}/state`)).json()).device_secret_tainted, undefined);
    const rec = store.lookup(a.id).rec;
    assert.equal(deviceSecretTainted(rec), true);
    store.update(rec, { sessionId: 'sess3' });
    assert.equal(deviceSecretTainted(rec), false);
});

test('taint: never reads a body, POST only, unknown id 404', async () => {
    const { id } = await link();
    const r = await taint(id, { headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ value: 'hunter2' }) });
    assert.equal(r.status, 200);
    const rec = store.lookup(id).rec;
    assert.doesNotMatch(JSON.stringify(rec), /hunter2/);
    assert.ok(logs.every((l) => !l.includes('hunter2')));
    assert.equal((await fetch(`${base}/live/${id}/taint`)).status, 405);
    assert.equal((await taint('0'.repeat(32))).status, 404);
});

test('taint: a link with no session is refused with 409 no_session', async () => {
    const { id } = await link();
    store.update(store.lookup(id).rec, { sessionId: null });
    const r = await taint(id);
    assert.equal(r.status, 409);
    assert.equal((await r.json()).error, 'no_session');
});

test('taint: survives a bridge restart (the store is flushed and loaded back)', async () => {
    const { id } = await link('sess1');
    await taint(id);
    store.flush();
    const again = new LinkStore({ path: store.path });
    const rec = again.lookup(id).rec;
    assert.equal(rec.deviceSecret.sessionId, 'sess1');
    assert.equal(typeof rec.deviceSecret.at, 'number');
    assert.equal(deviceSecretTainted(rec), true);

    // And a restarted bridge on that store still says so to the MCP server.
    const app2 = createBridge({ client: mockClient(), store: again, log: () => {}, config: { bridgeToken: BRIDGE_TOKEN, tunnelCheckMs: 50 } });
    const srv2 = createServer(app2.handler);
    await new Promise((r) => srv2.listen(0, '127.0.0.1', r));
    try {
        const st = await (await fetch(`http://127.0.0.1:${srv2.address().port}/api/state`, {
            method: 'POST', headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${BRIDGE_TOKEN}` }, body: JSON.stringify({ session_id: 'sess1' }),
        })).json();
        assert.equal(st.device_secret_tainted, true);
    } finally {
        app2.close(); srv2.closeAllConnections?.(); await new Promise((r) => srv2.close(r));
    }

    // An untainted link persists without the field.
    const other = await link('sess2');
    store.flush();
    assert.equal(new LinkStore({ path: store.path }).lookup(other.id).rec.deviceSecret, undefined);
});
