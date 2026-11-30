import { lstat, readFile, realpath, unlink, writeFile } from 'node:fs/promises';
import { request } from 'node:http';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { defaultOperatorPort, defaultPhonePort, startRelay, tests } from './relay.mjs';

const tokenPattern = /^[A-Za-z0-9_-]{43}$/;

class CLIError extends Error {}

async function privateStatePath(input) {
    if (!input || !path.isAbsolute(input)) {
        throw new CLIError('Use --state with an absolute path in a private directory outside the repository.');
    }
    const parent = await realpath(path.dirname(input)).catch(() => {
        throw new CLIError('Create the private state directory first.');
    });
    const candidate = path.join(parent, path.basename(input));
    const checkout = await realpath(fileURLToPath(new URL('../../', import.meta.url)));
    const relative = path.relative(checkout, candidate);
    const outside = relative === '..' || relative.startsWith('..' + path.sep) || path.isAbsolute(relative);
    if (!outside) throw new CLIError('The state file must be outside the repository.');
    return candidate;
}

function validPort(value) {
    return Number.isInteger(value) && value > 0 && value <= 65535;
}

async function loadState(statePath) {
    try {
        const file = await lstat(statePath);
        if (!file.isFile() || (process.platform !== 'win32' && (file.mode & 0o077) !== 0)) throw new Error();
        const state = JSON.parse(await readFile(statePath, 'utf8'));
        if (state.version !== 1 || !tokenPattern.test(state.phoneToken) || !tokenPattern.test(state.operatorToken)
            || !validPort(state.phonePort) || !validPort(state.operatorPort)
            || state.phoneToken === state.operatorToken || state.phonePort === state.operatorPort
            || !(Date.parse(state.expiresAt) > Date.now())) throw new Error();
        return state;
    } catch {
        throw new CLIError('The private state file is missing, invalid, or expired.');
    }
}

function startPorts(args) {
    const ports = { phonePort: defaultPhonePort, operatorPort: defaultOperatorPort };
    const flags = new Map([['--phone-port', 'phonePort'], ['--operator-port', 'operatorPort']]);
    for (let i = 0; i < args.length; i += 2) {
        const key = flags.get(args[i]);
        const value = Number(args[i + 1]);
        if (!key || !validPort(value)) throw new CLIError('Supply valid optional phone and operator ports.');
        ports[key] = value;
        flags.delete(args[i]);
    }
    if (ports.phonePort === ports.operatorPort) throw new CLIError('Phone and operator ports must differ.');
    return ports;
}

async function start(statePath, args) {
    const ports = startPorts(args);
    const relay = await startRelay(ports).catch(() => {
        throw new CLIError('Could not start the relay on the requested loopback ports.');
    });
    const { phonePort, operatorPort, phoneToken, operatorToken, expiresAt } = relay;
    const state = { version: 1, phonePort, operatorPort, phoneToken, operatorToken, expiresAt };
    const stop = () => { void relay.stop(); };
    let wroteState = false;
    process.once('SIGINT', stop);
    process.once('SIGTERM', stop);
    try {
        await writeFile(statePath, JSON.stringify(state) + '\n', { flag: 'wx', mode: 0o600 }).catch(() => {
            throw new CLIError('Could not create the private state file. Use a new path.');
        });
        wroteState = true;
        console.log(JSON.stringify({ phonePort, operatorPort, expiresAt }));
        await relay.closed;
    } finally {
        process.removeListener('SIGINT', stop);
        process.removeListener('SIGTERM', stop);
        await relay.stop();
        if (wroteState) {
            try {
                const written = JSON.parse(await readFile(statePath, 'utf8'));
                if (written.operatorToken === operatorToken && written.phoneToken === phoneToken) {
                    await unlink(statePath);
                }
            } catch {
                // A missing or replaced state file does not affect the stopped session.
            }
        }
    }
}

async function operator(state, route, body) {
    let reply;
    try {
        reply = await new Promise((resolve, reject) => {
            const payload = body === undefined ? undefined : JSON.stringify(body);
            const message = request({
                hostname: '127.0.0.1',
                port: state.operatorPort,
                path: route,
                method: payload === undefined ? 'GET' : 'POST',
                agent: false,
                headers: {
                    Authorization: 'Bearer ' + state.operatorToken,
                    ...(payload === undefined ? {} : {
                        'Content-Type': 'application/json',
                        'Content-Length': Buffer.byteLength(payload)
                    })
                }
            }, response => {
                const chunks = [];
                let size = 0;
                response.on('data', chunk => {
                    size += chunk.length;
                    if (size > 128 * 1024) {
                        message.destroy(new Error());
                        return;
                    }
                    chunks.push(chunk);
                });
                response.once('error', reject);
                response.once('end', () => resolve({
                    status: response.statusCode,
                    text: Buffer.concat(chunks).toString('utf8')
                }));
            });
            message.setTimeout(5_000, () => message.destroy(new Error()));
            message.once('error', reject);
            message.end(payload);
        });
    } catch {
        throw new CLIError('The local operator listener is unavailable.');
    }
    if (reply.status < 200 || reply.status >= 300) {
        if (reply.status === 409) throw new CLIError('The phone is not ready or a diagnostic job is still active.');
        throw new CLIError('The local relay rejected the operator request (HTTP ' + reply.status + ').');
    }
    return JSON.parse(reply.text);
}

async function main(args) {
    const [flag, input, command, ...rest] = args;
    if (flag !== '--state' || !['start', 'pair', 'status', 'run', 'result', 'stop'].includes(command)) {
        throw new CLIError('Usage: node tools/live-test/cli.mjs --state <absolute private path> start|pair|status|run <test>|result [id]|stop');
    }
    const statePath = await privateStatePath(input);
    if (command === 'start') {
        await start(statePath, rest);
        return;
    }
    if ((command === 'run' && (rest.length !== 1 || !tests.includes(rest[0])))
        || (command === 'result' && rest.length > 1)
        || (!['run', 'result'].includes(command) && rest.length !== 0)) {
        throw new CLIError('Invalid arguments for this live-test command.');
    }

    const state = await loadState(statePath);
    let result;
    switch (command) {
        case 'pair':
            await operator(state, '/v1/status');
            console.log(state.phoneToken);
            return;
        case 'status': result = await operator(state, '/v1/status'); break;
        case 'run': result = await operator(state, '/v1/jobs', { test: rest[0] }); break;
        case 'result':
            result = await operator(state, '/v1/result' + (rest.length ? '?id=' + encodeURIComponent(rest[0]) : ''));
            break;
        case 'stop': result = await operator(state, '/v1/stop', {}); break;
    }
    console.log(JSON.stringify(result, null, 2));
}

main(process.argv.slice(2)).catch(error => {
    console.error(error instanceof CLIError ? error.message : 'The live-test CLI could not complete the operation.');
    process.exitCode = 1;
});
