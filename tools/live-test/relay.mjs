import { createHash, randomBytes, randomUUID, timingSafeEqual } from 'node:crypto';
import { createServer } from 'node:http';

export const defaultPhonePort = 8765;
export const defaultOperatorPort = 8766;
export const tests = Object.freeze(['snapshot', 'pcm', 'transmission', 'misfire']);

const outcomes = ['success', 'failure', 'cancelled'];
const tokenPattern = /^[A-Za-z0-9_-]{43}$/;
const idPattern = /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/;
const requestLimit = 512;
const reportLimit = 64 * 1024;
const resultRequestLimit = 96 * 1024;
const historyLimit = 12;

class RequestError extends Error {
    constructor(status, message) {
        super(message);
        this.status = status;
    }
}

function send(response, status, body) {
    if (response.destroyed || response.headersSent) return;
    response.writeHead(status, {
        'Content-Type': 'application/json; charset=utf-8',
        'Cache-Control': 'no-store',
        'X-Content-Type-Options': 'nosniff',
        ...(status >= 400 ? { Connection: 'close' } : {})
    });
    response.end(JSON.stringify(body));
}

function authorized(request, expected) {
    const match = /^Bearer ([A-Za-z0-9_-]{43})$/i.exec(request.headers.authorization ?? '');
    return match !== null && tokenPattern.test(match[1])
        && timingSafeEqual(Buffer.from(match[1]), Buffer.from(expected));
}

function readJSON(request, limit) {
    const mime = (request.headers['content-type'] ?? '').split(';')[0].trim().toLowerCase();
    if (mime !== 'application/json') throw new RequestError(415, 'Send a JSON request body.');
    const declared = request.headers['content-length'];
    if (declared !== undefined && Number(declared) > limit) {
        throw new RequestError(413, 'Request body is too large.');
    }

    return new Promise((resolve, reject) => {
        const chunks = [];
        let size = 0;
        request.on('data', chunk => {
            size += chunk.length;
            if (size > limit) {
                request.pause();
                reject(new RequestError(413, 'Request body is too large.'));
                return;
            }
            chunks.push(chunk);
        });
        request.once('end', () => {
            try {
                const text = new TextDecoder('utf-8', { fatal: true }).decode(Buffer.concat(chunks));
                const body = JSON.parse(text);
                if (body === null || Array.isArray(body) || typeof body !== 'object') throw new Error();
                resolve(body);
            } catch {
                reject(new RequestError(400, 'Expected one JSON object.'));
            }
        });
        const rejectInterrupted = () => reject(new RequestError(400, 'Request body was interrupted.'));
        request.once('aborted', rejectInterrupted);
        request.once('error', rejectInterrupted);
    });
}

function hasOnlyKeys(body, keys) {
    return Object.keys(body).every(key => keys.includes(key));
}

function describeJob(job) {
    return job ? { id: job.id, test: job.test, status: job.status } : null;
}

function createListener(handler) {
    return createServer({
        headersTimeout: 5_000,
        requestTimeout: 8_000,
        keepAliveTimeout: 1_000,
        maxHeaderSize: 4_096
    }, handler);
}

function listen(server, port) {
    return new Promise((resolve, reject) => {
        server.once('error', reject);
        server.listen(port, '127.0.0.1', () => {
            server.removeListener('error', reject);
            resolve(server.address().port);
        });
    });
}

function closeListener(server) {
    return new Promise(resolve => {
        const force = setTimeout(() => server.closeAllConnections(), 2_000);
        force.unref();
        server.close(() => {
            clearTimeout(force);
            resolve();
        });
    });
}

export async function startRelay({
    phonePort = defaultPhonePort,
    operatorPort = defaultOperatorPort,
    sessionMs = 45 * 60_000,
    onlineMs = 12_000,
    pendingMs = 20_000,
    runningMs = 3 * 60_000,
    now = Date.now
} = {}) {
    if (phonePort !== 0 && phonePort === operatorPort) {
        throw new Error('Phone and operator ports must differ.');
    }
    const phoneToken = randomBytes(32).toString('base64url');
    const operatorToken = randomBytes(32).toString('base64url');
    const expiry = now() + sessionMs;
    const expiresAt = new Date(expiry).toISOString();

    const history = new Map();
    let active = null;
    let latest = null;
    let lastPoll = null;
    let phoneReady = false;
    let stopped = false;
    let expiryTimer;
    let closedResolve;
    const closed = new Promise(resolve => { closedResolve = resolve; });

    function stop() {
        if (stopped) return closed;
        stopped = true;
        clearTimeout(expiryTimer);
        active = null;
        latest = null;
        history.clear();
        void Promise.all([closeListener(phone), closeListener(operator)]).then(closedResolve);
        return closed;
    }

    function expireJob() {
        if (active && now() >= active.deadline) {
            active.status = 'expired';
            active = null;
            phoneReady = false;
        }
    }

    function online() {
        return lastPoll !== null && now() - lastPoll < onlineMs;
    }

    function redact(report) {
        return report.replaceAll(phoneToken, '[redacted]').replaceAll(operatorToken, '[redacted]');
    }

    function enqueue(test) {
        if (!tests.includes(test)) throw new RequestError(400, 'Unknown diagnostic test.');
        if (active) throw new RequestError(409, 'A diagnostic test is already pending or running.');
        if (!online() || !phoneReady) throw new RequestError(409, 'The phone must be online and ready.');
        const job = { id: randomUUID(), test, status: 'pending', deadline: now() + pendingMs };
        active = job;
        latest = job;
        history.set(job.id, job);
        if (history.size > historyLimit) history.delete(history.keys().next().value);
        return describeJob(job);
    }

    function poll(ready) {
        lastPoll = now();
        phoneReady = ready;
        if (!ready || active?.status !== 'pending') return { expiresAt, job: null };
        active.status = 'running';
        active.deadline = now() + runningMs;
        phoneReady = false;
        return { expiresAt, job: { id: active.id, test: active.test } };
    }

    function storeResult(body) {
        const { id, outcome, report } = body;
        if (!hasOnlyKeys(body, ['id', 'outcome', 'report']) || typeof id !== 'string'
            || !idPattern.test(id) || !outcomes.includes(outcome)
            || (report !== undefined && typeof report !== 'string')) {
            throw new RequestError(400, 'Invalid diagnostic result.');
        }
        if (report !== undefined && Buffer.byteLength(report) > reportLimit) {
            throw new RequestError(413, 'Diagnostic report is too large.');
        }

        const job = history.get(id);
        const digest = createHash('sha256').update(JSON.stringify([outcome, report ?? null])).digest('hex');
        if (job?.status === 'completed' && job.digest === digest) return { accepted: true };
        if (job === undefined || job !== active || job.status !== 'running') {
            throw new RequestError(409, 'The diagnostic job is no longer accepting results.');
        }
        job.status = 'completed';
        job.digest = digest;
        job.outcome = outcome;
        if (report !== undefined) job.report = redact(report);
        active = null;
        phoneReady = false;
        return { accepted: true };
    }

    function resultFor(id) {
        if (id !== null && !idPattern.test(id)) throw new RequestError(400, 'Invalid job ID.');
        const job = id === null ? latest : history.get(id);
        if (!job) return null;
        const result = describeJob(job);
        if (job.status === 'completed') {
            result.outcome = job.outcome;
            if (job.report !== undefined) result.report = job.report;
        }
        return result;
    }

    function usable(response) {
        if (!stopped && now() < expiry) return true;
        send(response, 410, { error: 'The live test session expired or stopped.' });
        void stop();
        return false;
    }

    function handler(scope, expectedToken) {
        return async (request, response) => {
            if (!authorized(request, expectedToken)) {
                send(response, 401, { error: 'Unauthorized.' });
                return;
            }
            if (!usable(response)) return;

            try {
                const url = new URL(request.url, 'http://127.0.0.1');
                const route = request.method + ' ' + url.pathname;
                expireJob();
                if (scope === 'operator' && route === 'GET /v1/status') {
                    send(response, 200, {
                        expiresAt,
                        phone: {
                            online: online(),
                            ready: online() && phoneReady && !active,
                            lastSeenAt: lastPoll === null ? null : new Date(lastPoll).toISOString()
                        },
                        job: describeJob(latest)
                    });
                    return;
                }
                if (scope === 'operator' && route === 'GET /v1/result') {
                    send(response, 200, { result: resultFor(url.searchParams.get('id')) });
                    return;
                }

                const stopRequested = route === 'POST /v1/stop';
                const resultPosted = scope === 'phone' && route === 'POST /v1/result';
                const polled = scope === 'phone' && route === 'POST /v1/poll';
                const jobRequested = scope === 'operator' && route === 'POST /v1/jobs';
                if (!stopRequested && !resultPosted && !polled && !jobRequested) {
                    throw new RequestError(404, 'No such endpoint.');
                }

                const body = await readJSON(request, resultPosted ? resultRequestLimit : requestLimit);
                if (!usable(response)) return;
                expireJob();
                if (stopRequested && hasOnlyKeys(body, [])) {
                    send(response, 200, { stopped: true });
                    void stop();
                } else if (resultPosted) {
                    send(response, 200, storeResult(body));
                } else if (polled && hasOnlyKeys(body, ['ready']) && typeof body.ready === 'boolean') {
                    send(response, 200, poll(body.ready));
                } else if (jobRequested && hasOnlyKeys(body, ['test'])) {
                    send(response, 201, { job: enqueue(body.test) });
                } else {
                    throw new RequestError(400, 'Invalid request.');
                }
            } catch (error) {
                if (error instanceof RequestError) send(response, error.status, { error: error.message });
                else send(response, 500, { error: 'The live test relay failed to handle the request.' });
            }
        };
    }

    const phone = createListener(handler('phone', phoneToken));
    const operator = createListener(handler('operator', operatorToken));
    try {
        const phoneAddress = await listen(phone, phonePort);
        const operatorAddress = await listen(operator, operatorPort);
        expiryTimer = setTimeout(stop, Math.max(0, expiry - now()));
        expiryTimer.unref();
        return { phonePort: phoneAddress, operatorPort: operatorAddress, phoneToken, operatorToken, expiresAt, stop, closed };
    } catch (error) {
        await stop();
        throw error;
    }
}
