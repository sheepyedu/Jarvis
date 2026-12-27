# Jarvis Relay verification

Local macOS arm64, 2026-12-27. All deliverables are under `relay/`. See [deployment instructions](README.md) and [wire contract](../docs/MOBILE_CONTRACT.md).

## Results

The command `node --test relay/tests/*.test.mjs` was run from the Jarvis project root. No third-party npm package is required by the Node service or these tests. The final clean run followed removal of all temporary tools, local Worker state and npm dependencies.

| Runtime | Tests | Passed | Failed | Skipped | Cancelled | Duration |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Node 20.20.2 | 33 | 33 | 0 | 0 | 0 | 1282.2875 ms |
| Node 22.24.0 | 33 | 33 | 0 | 0 | 0 | 849.587541 ms |
| Node 26.5.0 | 33 | 33 | 0 | 0 | 0 | 1320.610042 ms |
| Node 26.5.0, clean tree | 33 | 33 | 0 | 0 | 0 | 800.518125 ms |

- Node 26 `--check` passed for every .mjs and .ts source. Both SSH scripts passed `bash -n` and ShellCheck 0.12.0.
- Cloudflare development dependencies installed from the lock file with `npm ci --offline` after priming the cache. `npm run typecheck` and `npm run dry-run` succeeded. Wrangler 4.177.0 bundled 24.18 KiB (7.98 KiB gzip), binding the Room Durable Object and queue mode.
- Local Wrangler/workerd accepted a registration and rejected a mismatched owner with 403. After 103 pushes of 3,000 characters each, two concurrent drains returned 100 and 0 entries. Bidirectional WebSockets, control Ping/Pong, host replacement, offline broadcasts and operation after two 14-second idle periods succeeded.
- Captured Node stdout/stderr and inspected the in-memory records, mock DO records and fresh workerd DO SQLite files including WAL. No raw token, payload canary or device UUID appeared in those records. Wrangler's independent local developer trace database did capture the pending request URL with its routing parameters. Use synthetic data in development and keep external access logs and tracing disabled. Workers Observability is disabled in the supplied configuration.
- Docker Compose 5.8.1 accepted the configuration. Caddy 2.11.9 validated the Caddyfile. A real local Caddy HTTP reverse proxy passed the health, Bearer, WebSocket and log-canary smoke checks. The SSH test intercepted the archive locally and checked options, settings and private-key inclusion.
- A real loopback HTTP/2 provider received Node's APNs requests. A fetch stub received the Worker requests. Both signing paths passed P-256 verification, claim, cache and payload checks with an ephemeral key.

## Integration and limits

`conn` requests a client ID. A missing ID gets a server UUID. The host receives `{cid,frame}` and a client receives the unwrapped frame. Pending drains return `{ok,items:[{id,device_id,enc}]}`. Without an operator token, registration uses first-use pinning of a lowercase SHA-256 hex `host_secret_hash`. Node registrations and queues live in memory. Workers persist them in Durable Objects.

Node initiates control Ping every 20 seconds. Cloudflare's [hibernation runtime](https://developers.cloudflare.com/durable-objects/best-practices/websockets/#automatic-pingpong-handling) automatically answers the endpoint Pings. Both Mac and iOS transport sources already issue them at 20 seconds. An external client on Workers should follow the same cadence.

No remote deployment, live Apple delivery, public certificate issuance or signed iPhone test was performed. A Docker daemon was unavailable on this machine. The SSH installer and systemd units have not run on a real VPS. The included RFC 6455 tests cover the specified cases and malformed frames, with no external compliance certification claimed.

## Clean run output

```text
✔ Cloudflare edge and Node enforce identical validation and protected health/queue semantics (94.230125ms)
✔ hibernating DO: isolation, direct/broadcast, host replacement, disconnect, errors, binary and size cap (3.786666ms)
✔ DO keeps its sliding window across hibernation and enforces eight clients (15.398833ms)
✔ a closed host that wakes a sleeping DO still triggers the offline broadcast (6.169917ms)
✔ DO storage: 100 full-size items, no raw canaries, rehydration, alarm expiry and rescheduling (129.57975ms)
✔ SSH package limits files and credentials, checks arguments and never places the token in argv (312.348291ms)
✔ privacy: real server child process captures every stdout/stderr byte through SIGTERM (149.085334ms)
✔ privacy: inspect actual memory store bytes, logger allowlist and atomic drain (28.627625ms)
✔ readiness and bilingual setup page are public and contain no secret or query string (37.332167ms)
✔ registration pins a room owner on first use, rejects missing or changed proof and allows token rotation (40.806375ms)
✔ configured Bearer protects all v1 push routes, accepts registration without a host proof (22.360125ms)
✔ push validates rid, UUID, opaque fields, raw size and encoding without echoing bad inputs (33.428916ms)
✔ mock: 100-item FIFO cap, 24h boundary, room and device isolation, atomic concurrent drain (296.215542ms)
✔ queue: 100-item FIFO cap, 24h boundary, room and device isolation, atomic concurrent drain (243.242417ms)
✔ in-memory sweeper physically deletes expired items without a client drain (1.622083ms)
✔ Node and Worker JWTs verify with P-256, cache for 50 minutes and refresh at the boundary (2.879083ms)
✔ real loopback HTTP/2 POST to APNs stub: both origins, generic payload and sanitized rejection (16.91525ms)
✔ Worker fetch sends the same APNs request, forbids redirects and handles a provider error (1.38125ms)
✔ 64 rapid reconnects including abrupt disconnects never leave phantom slots (148.741333ms)
✔ 1,280 simultaneous uplink frames survive a paused host and preserve per-sender order (68.328917ms)
✔ backpressure evicts a stalled recipient without delaying a healthy peer (50.875916ms)
✔ RFC 6455: fragmented UTF-8 across byte boundaries, interleaved control, empty continuation (26.224916ms)
✔ RFC 6455: binary JSON, raw binary round trip and an exact 64-bit sequence (6.736208ms)
✔ RFC 6455: 400 KiB and exact 512 KiB messages, over-limit header closes with 1009 (17.906ms)
✔ RFC 6455: fragmented aggregate limit cannot be bypassed (5.875667ms)
✔ RFC 6455: reject masks, reserved bits/opcodes, invalid lengths, sequences, UTF-8 and close codes (24.586083ms)
✔ RFC 6455: close handshake echoes status and reason, empty close is valid (3.140625ms)
✔ ping challenge accepts the matching pong, detects an idle broken peer (365.748209ms)
✔ routing: raw/targeted/broadcast, cid spoof protection, same-prefix room isolation, host reconnect (16.638208ms)
✔ room limit: eight clients, unique assigned IDs, reject ambiguous live conn and bad targets (11.510458ms)
✔ handshake authentication, endpoint checks and rid syntax (18.301583ms)
✔ sliding rate window rolls over one frame at a time and rejects live frame 241 (1.767084ms)
✔ SIGTERM-style shutdown sends going away and waits for clean closure (0.79825ms)
ℹ tests 33
ℹ suites 0
ℹ pass 33
ℹ fail 0
ℹ cancelled 0
ℹ skipped 0
ℹ todo 0
ℹ duration_ms 800.518125
```

## Files

```text
relay/.gitignore
relay/README.md
relay/VERIFICATION.md
relay/cloudflare/package-lock.json
relay/cloudflare/package.json
relay/cloudflare/src/apns.mjs
relay/cloudflare/src/edge.mjs
relay/cloudflare/src/hibernation.mjs
relay/cloudflare/src/index.ts
relay/cloudflare/src/room.ts
relay/cloudflare/tsconfig.json
relay/cloudflare/wrangler.toml
relay/server/.dockerignore
relay/server/.env.example
relay/server/Caddyfile
relay/server/Dockerfile
relay/server/apns.mjs
relay/server/apple.mjs
relay/server/deploy-ssh.sh
relay/server/docker-compose.yml
relay/server/install-linux.sh
relay/server/jarvis-relay-https.service
relay/server/jarvis-relay.service
relay/server/memory.mjs
relay/server/protocol.mjs
relay/server/push.mjs
relay/server/routing.mjs
relay/server/server.mjs
relay/server/websocket.mjs
relay/tests/cloudflare.test.mjs
relay/tests/deployment.test.mjs
relay/tests/privacy.test.mjs
relay/tests/push.test.mjs
relay/tests/stress.test.mjs
relay/tests/websocket.test.mjs
relay/tests/wire.mjs
```
