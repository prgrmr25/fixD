import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import test from 'node:test';
import { startRelay } from './relay.mjs';

async function start(t, options = {}) {
    const relay = await startRelay({ phonePort: 0, operatorPort: 0, ...options });
    t.after(() => relay.stop());
    return relay;
}

async function call(port, token, route, body) {
    const headers = token === null ? {} : { Authorization: 'Bearer ' + token };
    if (body !== undefined) headers['Content-Type'] = 'application/json';
    const response = await fetch('http://127.0.0.1:' + port + route, {
        method: body === undefined ? 'GET' : 'POST',
        headers,
        body: body === undefined ? undefined : JSON.stringify(body),
        redirect: 'error',
        signal: AbortSignal.timeout(2_000)
    });
    return { status: response.status, data: await response.json() };
}

const phone = (relay, route, body) => call(relay.phonePort, relay.phoneToken, route, body);
const operator = (relay, route, body) => call(relay.operatorPort, relay.operatorToken, route, body);

test('requires independent tokens and keeps phone and operator scopes separate', async t => {
    const relay = await start(t);
    assert.equal(Buffer.from(relay.phoneToken, 'base64url').length, 32);
    assert.equal(Buffer.from(relay.operatorToken, 'base64url').length, 32);
    assert.equal(relay.phoneToken === relay.operatorToken, false);
    assert.equal((await call(relay.phonePort, null, '/v1/poll', { ready: true })).status, 401);
    assert.equal((await call(relay.phonePort, relay.operatorToken, '/v1/poll', { ready: true })).status, 401);
    assert.equal((await call(relay.operatorPort, relay.phoneToken, '/v1/status')).status, 401);
    assert.equal((await phone(relay, '/v1/jobs', { test: 'snapshot' })).status, 404);
    assert.equal((await phone(relay, '/v1/result')).status, 404);
    assert.equal((await operator(relay, '/v1/poll', { ready: true })).status, 404);
    const status = await operator(relay, '/v1/status');
    assert.equal(status.status, 200);
    assert.equal(new Date(status.data.expiresAt).toISOString(), status.data.expiresAt);
    const poll = await phone(relay, '/v1/poll', { ready: false });
    assert.equal(poll.status, 200);
    assert.deepEqual(poll.data, { expiresAt: status.data.expiresAt, job: null });
});

test('delivers only one ready job and stores a redacted idempotent result', async t => {
    const relay = await start(t);
    assert.equal((await operator(relay, '/v1/jobs', { test: 'pcm' })).status, 409);
    await phone(relay, '/v1/poll', { ready: false });
    assert.equal((await operator(relay, '/v1/jobs', { test: 'pcm' })).status, 409);
    await phone(relay, '/v1/poll', { ready: true });

    assert.equal((await operator(relay, '/v1/jobs', { test: 'unknown' })).status, 400);
    const accepted = await operator(relay, '/v1/jobs', { test: 'pcm' });
    assert.equal(accepted.status, 201);
    const job = accepted.data.job;
    assert.equal(job.status, 'pending');
    assert.equal((await operator(relay, '/v1/jobs', { test: 'misfire' })).status, 409);

    const result = { id: job.id, outcome: 'success', report: 'Example ' + relay.phoneToken + ' ' + relay.operatorToken };
    assert.equal((await phone(relay, '/v1/result', result)).status, 409);
    assert.deepEqual((await phone(relay, '/v1/poll', { ready: false })).data, { expiresAt: relay.expiresAt, job: null });
    assert.deepEqual((await phone(relay, '/v1/poll', { ready: true })).data, {
        expiresAt: relay.expiresAt, job: { id: job.id, test: 'pcm' }
    });
    assert.deepEqual((await phone(relay, '/v1/poll', { ready: true })).data, { expiresAt: relay.expiresAt, job: null });
    assert.equal((await phone(relay, '/v1/result', { ...result, id: randomUUID() })).status, 409);
    assert.deepEqual(await phone(relay, '/v1/result', result), { status: 200, data: { accepted: true } });
    assert.deepEqual(await phone(relay, '/v1/result', result), { status: 200, data: { accepted: true } });
    assert.equal((await phone(relay, '/v1/result', { ...result, report: 'Different' })).status, 409);

    const retrieved = await operator(relay, '/v1/result?id=' + job.id);
    assert.deepEqual(retrieved.data.result, {
        id: job.id, test: 'pcm', status: 'completed', outcome: 'success', report: 'Example [redacted] [redacted]'
    });
    assert.equal((await operator(relay, '/v1/jobs', { test: 'misfire' })).status, 409);
});

test('rejects stale readiness, expired jobs, and oversized or malformed requests', async t => {
    let time = Date.now();
    const relay = await start(t, { now: () => time, onlineMs: 1_000, pendingMs: 5_000, runningMs: 8_000 });
    await phone(relay, '/v1/poll', { ready: true });
    time += 1_001;
    assert.equal((await operator(relay, '/v1/status')).data.phone.online, false);
    assert.equal((await operator(relay, '/v1/jobs', { test: 'transmission' })).status, 409);

    await phone(relay, '/v1/poll', { ready: true });
    const pending = (await operator(relay, '/v1/jobs', { test: 'transmission' })).data.job;
    time += 5_000;
    assert.deepEqual((await phone(relay, '/v1/poll', { ready: true })).data, { expiresAt: relay.expiresAt, job: null });
    assert.equal((await operator(relay, '/v1/result?id=' + pending.id)).data.result.status, 'expired');

    assert.equal((await phone(relay, '/v1/poll', { ready: 'yes' })).status, 400);
    assert.equal((await phone(relay, '/v1/poll', { ready: true, filler: 'x'.repeat(800) })).status, 413);
    const next = (await operator(relay, '/v1/jobs', { test: 'snapshot' })).data.job;
    await phone(relay, '/v1/poll', { ready: true });
    const oversized = { id: next.id, outcome: 'success', report: 'x'.repeat(64 * 1024 + 1) };
    assert.equal((await phone(relay, '/v1/result', oversized)).status, 413);
    time += 8_000;
    assert.equal((await phone(relay, '/v1/result', { id: next.id, outcome: 'success' })).status, 409);
    assert.equal((await operator(relay, '/v1/result')).data.result.status, 'expired');
});

test('the phone can stop the session and both listeners close', async t => {
    const relay = await start(t);
    assert.deepEqual(await phone(relay, '/v1/stop', {}), { status: 200, data: { stopped: true } });
    await relay.closed;
    await assert.rejects(() => phone(relay, '/v1/poll', { ready: true }));
    await assert.rejects(() => operator(relay, '/v1/status'));
});

test('the session expires and closes both listeners without another call', async t => {
    const relay = await start(t, { sessionMs: 200 });
    await relay.closed;
    await assert.rejects(() => operator(relay, '/v1/status'));
    await assert.rejects(() => phone(relay, '/v1/poll', { ready: true }));
});
