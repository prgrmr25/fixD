# Garage Signal live diagnostic test relay

Run with Node.js 22 or newer. The relay accepts four fixed read-only tests. The phone runs a requested test only after the user arms its ready screen. Jobs run once, with one job pending or running at a time.

## Start and pair

Create a private directory outside the repository. Use a new state filename for each session. On Windows, use a directory under your user profile so the state file inherits private access permissions.

    $liveTestDirectory = Join-Path $env:LOCALAPPDATA 'GarageSignal\LiveTest'
    New-Item -ItemType Directory -Path $liveTestDirectory -Force | Out-Null
    $liveTestState = Join-Path $liveTestDirectory 'session.json'
    node tools/live-test/cli.mjs --state $liveTestState start

The foreground process prints the two loopback ports and the session expiry. Expose only the phone listener at 127.0.0.1:8765 through the approved temporary HTTPS tunnel. The operator listener stays on 127.0.0.1:8766. To override these ports, append --phone-port or --operator-port and the desired port number to start.

In a separate terminal, set $liveTestState to the same path. Run pair only when entering the phone token into Garage Signal. Keep the token out of URLs and logs.

    node tools/live-test/cli.mjs --state $liveTestState pair
    node tools/live-test/cli.mjs --state $liveTestState status
    node tools/live-test/cli.mjs --state $liveTestState run pcm
    node tools/live-test/cli.mjs --state $liveTestState result
    node tools/live-test/cli.mjs --state $liveTestState stop

The run command accepts snapshot, pcm, transmission, or misfire. It requires a ready phone poll within the last 12 seconds. A pending job expires after 20 seconds. A dispatched job has three minutes to report a result. Pass a job ID to result to read an earlier job in the same session.

The phone listener accepts POST /v1/poll, POST /v1/result, and POST /v1/stop. All take JSON with a phone bearer token. Poll with {"ready":true} to receive one job or a null job. Each successful poll includes the session expiry in expiresAt. Post results with an id, an outcome of success, failure, or cancelled, and an optional report string up to 64 KiB. An identical result can be retried while the job is retained. Post {} to stop. The operator bearer token is separate and has its own listener.

The relay holds reports in memory for the active session. Both listeners stop after 45 minutes, on stop, or when the foreground process is interrupted. The CLI removes the private state file on normal shutdown. If the process is killed abruptly, discard its stale state file before starting again.

Run the local integration tests with:

    node --test tools/live-test/relay.test.mjs
