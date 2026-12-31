# JarvisMobileCore

Swift 6 library for iOS 18 and macOS 15. The app and notification service can both link the same SwiftPM product. There are no external dependencies. The wire contract is [MOBILE_CONTRACT.md](../../../docs/MOBILE_CONTRACT.md).

## Build and verification

Use full Xcode for XCTest. On the development Mac the global selection points at Command Line Tools, which lacks XCTest. The following setting only applies to the current shell.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift build
swift test
swift build -c release -Xswiftc -warnings-as-errors
swift build --scratch-path .build/ios-simulator \
  --sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" \
  --triple arm64-apple-ios18.0-simulator \
  -Xswiftc -application-extension -Xswiftc -warnings-as-errors
```

The suite has 211 XCTest cases. Five use an ephemeral loopback WebSocket listener with Network.framework and the production URLSession client. They cover first pair, signed reauthentication, a dropped pairing response, concurrent calls that return in reverse order, events, errors and revocation. The remaining tests use local fixtures and virtual clocks. No test requires an APNs certificate, a running relay, user Keychain credentials, a Mac desk or audio hardware.

| Suite | Cases |
|---|---:|
| PairingTests | 31 |
| CryptoTests | 33 |
| PushTests | 10 |
| SyncTests | 45 |
| PreviewCacheTests | 9 |
| VoiceTests | 50 |
| RecoveryTests | 9 |
| TransportTests | 9 |
| LocalWireTests | 5 |
| ModelTests | 10 |

## App integration

Keep a stable device UUID string and a separate outbox URL per paired Mac. Save the identity to the app Keychain before sending the first hello. Save only the pinned `MobileHost` metadata and device ID after a successful pair. The QR and its code must stay transient. Reuse the exact device ID spelling during reauthentication, notification handling and revocation.

```swift
import Foundation
import JarvisMobileCore

func pair(qr: String, deviceID: String, keychain: MobileKeychain) async throws -> RelayTransportClient {
    let uri = try PairingURI(qr)
    let identity = try keychain.identity(deviceID: deviceID) ?? MobileIdentity()
    try keychain.store(identity: identity, deviceID: deviceID)
    let client = RelayTransportClient(pairing: uri, identity: identity, deviceID: deviceID)
    try await client.connect()
    let key = try await client.pushKey()
    try keychain.store(pushKey: key, deviceID: deviceID)
    return client
}
```

- For later launches, construct `RelayTransportClient(host:identity:deviceID:)` with the stored host and identity. Both initializers accept a relay bearer token separately. A token never goes to the direct LAN URL. The connection uses the QR routing ID initially and the Mac host routing ID for reauthentication. The device routing ID is for per-device push routing.
- Subscribe to `await client.events()` and `await client.connectionStates()` before issuing calls. Each subscription has a 512-event buffer. On a connected transition, reconcile sync state and drain the outbox. On an authenticated `.revoked` transition, stop reconnecting and clear the corresponding keys, pinned record and local state. Use `CalmStatusReveal.update(healthy:now:)` on a UI timer with uptime in seconds.
- `MobileEnvelope` encodes its own snake-case field names. Use `MobileJSON.encoder()`, `MobileJSON.decoder()`, `MobileJSON.body(_:)` and `JSONValue.object(response.body).decode(T.self)` for ISO 8601 model dates and typed method bodies. Use a fresh request ID for each attempt and the same `opId` UUID for each retry of one intent.
- Create a main-actor `SyncOutboxEngine(fileURL:snapshot:transport:)`. Observe `snapshot`, `pending` and `conflicts`. Call `enqueue` synchronously for optimistic edits, `drain()` when connected, `reconnect()` to connect, fetch and acknowledge changes, then drain. Route sync events to `try await engine.receive(event)`. A noncontiguous cursor triggers paged rehydration. An explicit conflict resolution creates a new intent based on the server revision. A held mutation requires `confirm(id:)` or `discard(id:)`.
- Pass `isPrivate: true` for any request carrying private information, including attachments. Unknown memory updates, sensitive nested fields and private transitions also fail closed for disk persistence. The durable queue contains only eligible local mutations. Private-access RPCs exist for older clients. The current app does not offer private viewing or request a lease.
- Use `MobileVoicePipeline.startRequest(chatID:)` with `client.request`, then `begin(_:)` with the response. Supply a synchronous audio-player stop callback and send outbound `emit` messages through one ordered async sender. The result of `sendAudio`, `bargeIn` or `hangup` is the same envelope emitted by the callback. Send it only once. Feed incoming voice events to `receive(_:nowMs:)` and drive `tick(nowMs:)` from the playout clock. Use one millisecond clock consistently. PCM16 mono at 16 or 24 kHz is the Mac gateway's negotiated format. An alternate ADPCM host must provide a compatible codec through the app and the optional decoder hook. Use `connectionLost()` on interruption, `reconnected()` for a resumed session or `begin(_:)` with a fresh host session after a new start.
- `LoopbackTransport` implements the same protocol, exercises both cipher directions and accepts a synchronous RPC handler. `dropNextReplies(_:)` simulates a committed operation whose receipt is lost. `VoiceNetworkSimulator` accepts loss and reorder probabilities in 0...1, latency and jitter in milliseconds, and scripted delay, drop, blackout and handover windows.

## Cold starts and live refresh

The iPhone pairs each Mac with a dedicated Keychain identity. `MobilePreviewCache` stores an optional, disposable AES-GCM index in `Library/Caches/JarvisPreview/<deviceID>.bin`. Its application-specific HKDF key depends on the paired identity, the Mac identity and the device ID. Use a dedicated cache URL for every pairing. A missing, expired, unreadable or corrupted index is a cache miss. The app attempts a full sync even when it can show an index.

The allowlist includes chat titles and timestamps (80), ordinary to-dos and their revisions (256), non-private memory titles, categories and interaction metadata (512), and Work names and status (64). Each file is limited to 2 MiB and the reader rejects records older than seven days. No original portraits, contact keys, memory bodies, chat messages, file attachments, Work output, pending approval payloads, private reminders, reports, audio or credentials belong in this index. The independent durable outbox may contain non-private unsent message text. iOS complete file protection applies to both.

Pass `preview:` to the file-backed engine. A restored projection sets `showingPreview`, uses cursor zero, and overlays local pending edits. Do not edit partial memory cards or drain writes before a full snapshot replaces the preview. Deletion and private transitions invalidate the old projection. Use `flushPreview()` when entering the background. Call `detach()` before switching pairings, then delete both files and the identity when a pairing is explicitly revoked. Offline devices cannot learn revocation until they communicate with the host.

During foreground use the app subscribes to encrypted events and runs a delta check about every 15 seconds to catch a missing final event. Reconnection and foreground entry trigger immediate reconciliation. A missing cursor interval requests a fresh paged snapshot. No background timer guarantee is assumed.

## Notification extension

Both targets need access to the same shared Keychain group. `MobileKeychain(pushAccessGroup:)` defaults to `group.local.jarvis.mobile`. Use the access group provisioned for the signed targets. The app identity remains in its own Keychain service. Only the push key is shared and it is device-only. Honor the preview setting before decryption. Keep the generic alert if the key is missing, the device is locked before first unlock, or authentication fails.

```swift
func preview(enc: String, deviceID: String, keychain: MobileKeychain) throws -> MobileNotificationPayload? {
    guard let key = try keychain.pushKey(deviceID: deviceID) else { return nil }
    return try EncryptedPushCodec.decrypt(enc: enc, pushKey: key, deviceID: deviceID)
}
```

## Cross-implementation vectors

[TestVectors.json](TestVectors.json) contains independent Node crypto reference bytes, the plaintext for each sample, public keys, fixed test seeds, timestamps, signatures, session identifiers and one encrypted push. The first secret is the 32 bytes `00 01 … 1f`. Key and route outputs are hexadecimal. Short fields, proofs and the push blob use unpadded base64url. Encrypted frame ciphertext and tag use standard Base64. The hello timestamp uses the same unsigned 64-bit big-endian encoding as the Mac gateway. Validate Ed25519 signatures against the signed transcript since a signer can randomize its output.

| Field | Expected bytes |
|---|---|
| QR rid | `75ce54eec293676f5f85b64c34cbd694ff1dfad3a16948df74894df55087c3ba` |
| Host rid | `c55d8b9bd18d1abf6ab5881390ee852c147ced1d07b7a404f74fd4a4e8fdd9ea` |
| Device rid | `85facb8557bba3b0c8d1bf100e6e21357a94453f2c79ca8069fe3de3ca3a56de` |
| Pair PSK | `e026ef2fd4cb03f56b48977fe6504fbb3ff0b8ac8b161de30f7ea7c3cbfa59db` |
| Push key | `bd1549e8a19895c23aa88426972115c31b349bcb60fc55cf5bf77312390f63e8` |
| Client-to-server key | `3e68ca082d5440d27f888b8628e0de4b4d306cbb16b7ba2da8f1f81d64cf2bfb` |
| Server-to-client key | `c4bc39d94243233a489de48a93009e9d60901696e0db7ac7f9b9d54f332a60b3` |
| Client frame 1 | `faHbgwCdr5XOMipyJx22oezCB1vlgJpPamiVoplxGQ==` |
| Server frame 1 | `zrzrSn5g08gSYmlNwQeSn02yc4dtT1+1EPzlf2CoZQ==` |

## File inventory

- Package root contains `Package.swift`, `.gitignore`, `README.md` and `TestVectors.json`.
- `Sources/JarvisMobileCore/` contains `PairingURI.swift`, `MobileCrypto.swift`, `MobileKeychain.swift`, `MobileJSON.swift`, `MobileCategories.swift`, `MobileModels.swift`, `MobileTransportProtocol.swift`, `RelayTransportClient.swift`, `SyncProjection.swift`, `SyncOutboxEngine.swift`, `MobilePreviewCache.swift`, `AdaptiveJitterBuffer.swift`, `MobileVoicePipeline.swift` and `VoiceNetworkSimulator.swift`.
- `Tests/JarvisMobileCoreTests/` contains `PairingTests.swift`, `CryptoTests.swift`, `SyncTests.swift`, `PreviewCacheTests.swift`, `VoiceTests.swift`, `TransportTests.swift` and `LocalWireTests.swift`.

The package tests validate local transport, cryptography and state transitions. A deployed WSS relay, a signed app and extension with shared Keychain entitlements, remote APNs delivery, physical microphone and speaker paths, and live Codex calls require separate system integration checks.
