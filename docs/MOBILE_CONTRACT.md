# Jarvis Mobile & Zero-Knowledge Relay — Cross-Track Contract (v1)

> **Authoritative specification** for `relay/` (Node/Docker + Cloudflare Workers), `ios/Packages/JarvisMobileCore/`, `macOS/Jarvis/Mobile*.swift`, `ios/JarvisMobile/`, `ios/JarvisNotificationService/`, and `mobile-e2e/`.
> **Privacy Deadline (Hard Invariant)**: The relay server MUST NEVER possess session keys, device private keys, or plaintext user content (chats, memories, todos, Work output, audio, or notification bodies). All plaintext stays strictly on Mac and paired iOS devices.

---

## 1. Pairing & Cryptography (Bit-for-Bit Identical Across Mac, iOS, Core)

### 1.1 Pairing QR URI (`jarvis://pair`)
Generated on Mac (`MobilePairingStore`), scanned or pasted on iOS:

```text
jarvis://pair?v=1&relay=<url_encoded_wss_or_https>&lan=<optional_ws_host_port>&rid=<64_hex_routing_id>&pk=<base64url_32B_mac_x25519_pub>&ik=<base64url_32B_mac_ed25519_pub>&code=<base64url_32B_pair_secret>&exp=<unix_sec>&name=<url_encoded_mac_name>
```

- `v`: `"1"` (required)
- `relay`: Optional HTTPS/WSS URL of self-hosted `jarvis-relay` (e.g. `https://relay.example.com` or `wss://relay.example.com`). At least one of `relay` or `lan` MUST be present.
- `lan`: Optional LAN direct endpoint (e.g. `ws://192.168.1.10:47910`).
- `rid`: Routing ID (`64` lowercase hex chars) = `hex(SHA256("jarvis-route-v1:" || pair_secret_raw_32B))`.
  - **The relay ONLY sees `rid`**, never `code` (`pair_secret`).
- `pk`: Mac static X25519 public key (32 bytes, base64url without `=`).
- `ik`: Mac static Ed25519 identity public key (32 bytes, base64url without `=`).
- `code`: 32-byte CSPRNG pairing secret (base64url without `=`). Valid until `exp` (default 10 minutes) or first successful pairing handshake.
- `exp`: Unix timestamp seconds. Reject expired QR codes.
- `name`: Display name of the Mac (max 64 UTF-8 chars, default `"Mac"`).

### 1.2 Key Derivation & E2EE Session Handshake (X25519 + Ed25519 + HKDF-SHA256 + AES-256-GCM)

1. **Pairing Authentication (First Connection)**:
   - iOS generates its own long-term Ed25519 identity keypair `(client_ik_priv, client_ik_pub)` and X25519 static keypair `(client_pk_priv, client_pk_pub)` stored in iOS Keychain (and App Group Keychain for the `push_key`).
   - Derive `pair_psk = HKDF-SHA256(ikm: pair_secret, salt: "jarvis-pair-v1", info: mac_ik_pub || mac_pk_pub, len: 32)`.
   - Derive persistent `device_routing_id = hex(SHA256("jarvis-device-route-v1:" || mac_ik_pub || client_ik_pub))` and host `host_routing_id = hex(SHA256("jarvis-host-route-v1:" || mac_ik_pub))`.
   - Derive **E2EE Push Key** (stored in both Mac device record and iOS App Group Keychain):
     `push_key = HKDF-SHA256(ikm: X25519(client_pk_priv, mac_pk_pub), salt: "jarvis-push-v1", info: mac_ik_pub || client_ik_pub, len: 32)`.
   - iOS sends `client_hello` (wrapped in relay outer envelope; handshake fields are public keys + ephemeral key + HMAC/signature proof over `pair_psk` so relay never learns `pair_secret`):
     ```json
     {
       "t": "hello",
       "v": 1,
       "device_id": "<uuid>",
       "device_name": "iPhone",
       "client_ik": "<b64url 32B>",
       "client_pk": "<b64url 32B>",
       "client_eph": "<b64url 32B X25519>",
       "nonce": "<b64url 16B>",
       "ts": 1798369000,
       "pair_proof": "<b64url HMAC-SHA256(pair_psk, client_ik||client_pk||client_eph||nonce||ts)>"
     }
     ```
     (For reconnections after pairing is persisted, `pair_proof` is omitted and `sig = Ed25519.Sign(client_ik_priv, "jarvis-reauth-v1:" || mac_ik_pub || client_eph || nonce || ts)` is sent instead; Mac checks `device_id` is in paired registry and NOT revoked!)
   - Mac verifies `pair_proof` (or `sig` for already-paired device), generates ephemeral X25519 `(mac_eph_priv, mac_eph_pub)`, signs `server_sig = Ed25519.Sign(mac_ik_priv, "jarvis-srv-hello-v1:" || client_ik || client_eph || mac_eph_pub || nonce || server_nonce)` and replies `server_hello`:
     ```json
     {
       "t": "server_hello",
       "v": 1,
       "mac_ik": "<b64url 32B>",
       "mac_pk": "<b64url 32B>",
       "mac_eph": "<b64url 32B X25519>",
       "server_nonce": "<b64url 16B>",
       "session_id": "<uuid>",
       "server_sig": "<b64url 64B Ed25519>"
     }
     ```
   - Both sides compute **Forward-Secret Session Keys**:
     - `shared1 = X25519(eph_priv, peer_eph_pub)`
     - `shared2 = X25519(static_priv, peer_static_pub)`
     - `ikm = shared1 || shared2`
     - `salt = nonce || server_nonce`
     - `c2s_key = HKDF-SHA256(ikm, salt, info: "jarvis-c2s-v1:" || session_id, len: 32)` (iOS -> Mac)
     - `s2c_key = HKDF-SHA256(ikm, salt, info: "jarvis-s2c-v1:" || session_id, len: 32)` (Mac -> iOS)

### 1.3 Encrypted Data Frame Format
Every post-handshake payload is encrypted with **AES-256-GCM**:
- 12-byte deterministic nonce: `direction_prefix (4B: "C2S\0" or "S2C\0") || uint64_be(seq)` where `seq` starts at `1` and strictly increments per frame.
- AAD: `session_id_utf8 || ":" || uint64_be(seq)`
- Receiver enforces anti-replay sliding window (64 frames) + rejects duplicate `seq` or `seq == 0`.
- Wire representation (JSON envelope transported transparently by Relay):
  ```json
  {
    "t": "enc",
    "sid": "<session_id>",
    "seq": 42,
    "ct": "<base64(ciphertext || 16B_gcm_tag)>"
  }
  ```

### 1.4 Encrypted Push Notification Format (Zero-Plaintext APNs)
Mac encrypts push body before sending to Relay's `POST /v1/push/send`:
- Inner plaintext JSON (`MobileNotificationPayload`):
  ```json
  {
    "id": "<uuid>",
    "kind": "work_done|work_question|dream_reminder|chat_reply|sync_alert",
    "title": "Work 任务已完成",
    "body": "Codex 已完成测试，共通过 419 项",
    "route": "work/<session_id>",
    "at": "2026-12-27T19:00:00Z",
    "badge": 1,
    "silent": false
  }
  ```
- Encrypt with `push_key` using AES-256-GCM: random 12-byte `iv`, AAD = `"jarvis-push-v1:" || device_id`.
- Output `enc_payload = base64url(iv || ciphertext || tag)` (max 3000 bytes so APNs 4KB limit is respected).
- Relay sends APNs payload:
  ```json
  {
    "aps": {
      "alert": {
        "title": "Jarvis",
        "body": "有新的进展，点击查看"
      },
      "mutable-content": 1,
      "sound": "default",
      "category": "JARVIS_UPDATE"
    },
    "jarvis_v": 1,
    "device_id": "<uuid>",
    "enc": "<enc_payload>"
  }
  ```
- On iOS, `JarvisNotificationService` (`UNNotificationServiceExtension`) reads `push_key` from App Group Keychain (`group.local.jarvis.mobile`), decrypts `enc`, and replaces `content.title`, `content.body`, and `userInfo["route"]`. If decryption fails or user enabled "Hide lockscreen preview", the generic fallback alert is shown safely without error.

---

## 2. Relay Server Wire Protocol (`relay/`)

Both the **Node/Docker server** (`relay/server/`) and **Cloudflare Workers Durable Objects** (`relay/cloudflare/`) MUST implement the EXACT same HTTP & WebSocket API:

### 2.1 Endpoints
- `GET /health` -> `200 OK` JSON: `{"ok":true,"service":"jarvis-relay","version":"1.0.0","apnsMode":"apns|mock|queue","uptimeSec":123}`
- `GET /` -> Lightweight bilingual setup status page (no secrets, shows server URL & readiness).
- `GET /v1/ws?role=host|client&rid=<64_hex>&conn=<optional_id>` (WebSocket Upgrade):
  - `rid`: 64 lowercase hex characters (validates regex `^[0-9a-f]{64}$`).
  - Optional `Authorization: Bearer <relay_access_token>` if operator configured `RELAY_ACCESS_TOKEN` (protects personal self-hosted relay from unauthorized third-party use; token can be included in pairing setup or kept optional for private networks).
  - Relay maintains room keyed by `rid`: 1 active `host` (Mac; new host connection gracefully replaces stale host) + up to 8 concurrent `client` connections (iPhones/iPads).
  - Frame routing:
    - Messages from `client` (JSON `{"to":"host","client_id":"...","frame":{...}}` or raw frame auto-wrapped with assigned `cid`) are forwarded ONLY to `host` tagged with `cid`.
    - Messages from `host` (`{"to":"<cid>","frame":{...}}` or `{"to":"*","frame":{...}}`) are forwarded ONLY to matching `client`(s).
    - Relay enforces max frame size `512 KiB`, per-connection sliding-window rate limit (e.g. 240 frames/sec to support voice PCM/Opus + streaming), WebSocket ping/pong keepalive (20s), and sends `{"t":"relay_status","host_online":bool,"clients":n}` on join/leave.
    - **HARD PRIVACY RULE**: Relay MUST NEVER log frame bodies, `ct`, `enc`, `code`, or auth tokens. Logs may only include sanitized `rid_prefix` (first 8 chars), event type, byte length, and latency.
- `POST /v1/push/register` (authenticated by `rid` + `host_secret_hash` or `RELAY_ACCESS_TOKEN`):
  - Registers opaque APNs device token for `(rid, device_id)` in memory / DO storage (never logs raw device token).
- `POST /v1/push/send`:
  - Body: `{"rid":"<64_hex>","device_id":"<uuid>","enc":"<base64url>","fallback_title":"Jarvis","fallback_body":"有新的进展","sandbox":true}`
  - If `APNS_MODE=apns` (cert `.p8`, `APNS_KEY_ID`, `APNS_TEAM_ID`, `APNS_BUNDLE_ID` configured): signs ES256 JWT (cached 50 min) and dispatches HTTP/2 POST to `api.sandbox.push.apple.com` or `api.push.apple.com`.
  - If `APNS_MODE=mock` or `queue` (when Apple cert not yet supplied): stores encrypted push item (TTL 24h, max 100/device, ZERO plaintext) in pending encrypted queue; returns `{"ok":true,"delivered":"queued","mode":"queue|mock","id":"..."}`.
- `GET /v1/push/pending?rid=<64_hex>&device_id=<uuid>`:
  - Allows paired client (or test harness) to drain queued encrypted push envelopes when APNs cert is not yet installed.

---

## 3. Application-Level E2EE RPC & Sync Protocol (Inside AES-256-GCM Frame)

All inner decrypted JSON payloads share a uniform envelope:

```json
{
  "kind": "req|res|event|voice|ping|pong",
  "id": "<uuid>",
  "op": "<method_name>",
  "op_id": "<optional idempotency uuid for all mutations>",
  "base_rev": 12,
  "cursor": 108,
  "ts": 1798369000123,
  "body": { ... }
}
```

### 3.1 Supported RPC Methods (`op`)
- **Session & Sync**:
  - `sync.snapshot` -> Full initial state (chats summary, todos, non-private memories, work sessions, dream digest, daily review, Mac preferences/theme/tone/language, `sync_cursor`, device capabilities & permission cap). **Private memories are NEVER included in default snapshot.**
  - `sync.delta` (`since_seq`) -> Ordered list of delta events since `since_seq`; returns `{"gap":true}` if history was compacted so client re-hydrates cleanly.
  - `sync.ack` (`cursor`) -> Client confirms processed cursor.
- **Chat (Home)**:
  - `chat.list`, `chat.get` (`chat_id`, `before_seq`, `limit`)
  - `chat.send` (`op_id`, `chat_id` or `new_chat:true`, `text`, `scope`, `attachments`) -> Idempotent by `op_id`! Streams `event: chat.delta` and `event: chat.done`.
  - `chat.stop` (`chat_id`), `chat.steer` (`op_id`, `chat_id`, `text`)
- **Todos**:
  - `todo.create` (`op_id`, `text`, `due`, `priority`)
  - `todo.update` (`op_id`, `todo_id`, `base_rev`, partial patch `{text?, due?, priority?, finished?}`) -> Field-level merge; returns conflict if same field modified concurrently on Mac!
  - `todo.delete` (`op_id`, `todo_id`, `base_rev`)
  - `todo.resolve_proposal` (`op_id`, `todo_id`, `accept:bool`)
- **Memory and legacy private-access compatibility**:
  - The current iPhone app shows non-private memories only. Private memories are viewed on the Mac. The iPhone app provides no private-memory screen, biometric prompt or private-access request. New pairings have private access disabled. Mac settings allow revoking an existing legacy grant.
  - `memory.list` (`category?`, `query?`, `include_private:false`)
  - Legacy protocol only: `memory.unlock_private` (`biometric_attestation_ts`, `challenge_sig`) requires an existing device grant, a fresh timestamp and a valid signature bound to the current session. A successful request grants a five-minute, in-memory lease (`never_cache:true`). Private reads without a valid lease must fail with `private_locked`. Revocation invalidates access immediately. Keep replay, cross-session isolation, expiration and no-persistence checks in the protocol suites.
  - `memory.create` (`op_id`, `category`, `title`, `body`, `is_private`, `state`, `fields`)
  - `memory.update` (`op_id`, `memory_id`, `base_rev`, partial patch) -> Field-level merge + conflict detection.
  - `memory.organize` (`op_id`, `action: "merge|archive|pin|unpin|freeze|unfreeze"`, `ids`)
- **Dreaming & Review**:
  - `dream.status` -> Latest digest, pending proposals/questions, next run time, attention items.
  - `dream.action` (`op_id`, `item_id`, `decision: "accept|dismiss|snooze"`)
  - `dream.trigger` (`op_id`, `kind: "incremental|daily"`)
  - `review.get` (`date_iso`) -> Hourly activity, completed todos, daily/weekly summary.
- **Work & Multi-Agent**:
  - `work.list` -> All active & recent Work sessions (Codex, Antigravity, Claude, DSH, remote hosts), live status, pending questions/gates.
  - `work.stream` (`session_id`, `direction: "hydrate|older|after"`, `seq`, `limit`) -> Matches Jarvis's existing pagination contract!
  - `work.launch` (`op_id`, `agent`, `cwd`, `access`, `memory_scope`, `prompt`, `model?`) -> Enforces Mac's configured `maxMobileAccess` cap!
  - `work.steer` (`op_id`, `session_id`, `text`), `work.stop` (`session_id`), `work.answer_gate` (`op_id`, `session_id`, `gate_id`, `choice`)
- **Full-Duplex Mobile Voice (`kind: "voice"` + RPC)**:
  - `voice.start` (`op_id`, `chat_id`, `engine: "codex|local"`, `sample_rate: 16000|24000`, `codec: "pcm16|adpcm"`) -> Returns `voice_session_id`, initial `turn_id = 1`.
  - `voice.audio_up` (`voice_session_id`, `turn_id`, `seq`, `ts_ms`, `pcm_b64`, `rms`) — Client -> Mac
  - `voice.audio_down` (`voice_session_id`, `turn_id`, `seq`, `ts_ms`, `pcm_b64`, `rms`) — Mac -> Client
  - `voice.barge_in` (`voice_session_id`, `new_turn_id`, `client_ts_ms`, `reason: "speech|tap_stop"`) — **0ms local stop on iOS**; Mac immediately drops/cancels any `turn_id < new_turn_id` output and signals Codex/local TTS stop.
  - `voice.transcript` (`voice_session_id`, `turn_id`, `role: "user|assistant"`, `text`, `is_final`, `dedup_id`)
  - `voice.state` (`voice_session_id`, `turn_id`, `phase: "connecting|listening|thinking|speaking|reconnecting|ended"`, `rtt_ms`, `jitter_ms`, `slow_network:bool`)
  - `voice.hangup` (`voice_session_id`, `keep_background_turn:bool`)
- **Device & Security**:
  - `device.revoke_notice` (Mac -> iOS immediately before closing socket on revoke)
  - `push.test` (`op_id`) -> Sends encrypted test push through relay to verify roundtrip.

### 3.2 Concurrency, Idempotency & Conflict Rules (Solving Mac + Phone Concurrent Edits)
1. **Idempotency (`op_id`)**: Every mutation carries a client-generated UUID `op_id`. Mac persists recent `op_id -> receipt` (LRU 10,000 entries, 7 days). Weak-network retries with the same `op_id` return the EXACT original receipt with `"deduped": true` — **ZERO duplicate chats, ZERO duplicate Work tasks, ZERO duplicate todos**.
2. **Field-Level Optimistic Merge (`base_rev`)**:
   - Every mutable entity (Todo, Memory) has integer `rev` (incremented on every Mac or iOS write) and `field_revs: [String: Int]`.
   - If Mac edited `todo.due` (rev 5 -> 6) while iOS edited `todo.text` based on `base_rev: 5`: Mac auto-merges BOTH changes cleanly into rev 7 with zero conflict!
   - If BOTH Mac and iOS modified the SAME field (`todo.text`) since `base_rev: 5`: Mac returns `{"conflict": true, "entity": ..., "server_version": ..., "client_patch": ..., "conflicting_fields": ["text"]}` so iOS presents a clean one-tap `SyncConflictSheet` ("保留手机修改" / "采用电脑版本") — never silently clobbering user data!
3. **High-Risk Offline Hold**:
   - Low-risk offline mutations (`todo.*`, `memory.*`, `dream.action`) drain automatically in FIFO order upon reconnect.
   - High-risk offline mutations (`work.launch`, `chat.send` with side-effect tools) queued for `> 300s` offline are held as `"needs_confirm"` drafts on reconnect so a delayed network restoration never unexpectedly fires an outdated command on Mac.

---

## 4. Cold start and delivery

The phone keeps a bounded, per-pairing encrypted preview. Live events normally drive updates. An active phone also checks for missed changes about every 15 seconds. A delta gap requires a fresh snapshot. Neither a cached preview nor a stale transport grants access. Watch uses its own iCloud files, independent of these RPCs.
