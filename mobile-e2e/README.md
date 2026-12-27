# Jarvis Mobile end-to-end lab

Run from any directory on the development Mac with full Xcode, Python 3 and Node.js 20 or newer.

```sh
bash mobile-e2e/run-all.sh
```

The runner selects `/Applications/Xcode.app/Contents/Developer` for this invocation. It writes the interactive report (`output/mobile-e2e/report.html`), Markdown summary (`output/mobile-e2e/report.md`) and JSON evidence (`output/mobile-e2e/report.json`) to `../output/mobile-e2e/`. A failed assertion, incomplete suite, missing audit input, relay policy closure, source drift or canary hit makes the command exit unsuccessfully. Run a single instance at a time because the evidence paths are shared.

## How the test works

- `stage.py` copies desktop Swift sources to the ignored `NativeSources/` build input. It strips only the desktop application entry point from the copy of JarvisApp.swift. It byte-checks the Mac mobile implementations and records SHA-256 digests for the tested sources, contract and reference vectors. SwiftPM builds this as DeskTwin alongside the sibling JarvisMobileCore package. Use the runner for the initial build and to restage after desktop changes.
- `invoke.py` creates a disposable home under the evidence directory. No existing pairing registry or personal desk is used. The Mac runs real MobilePairingStore, MobileCipher, MobileSyncCoordinator, MobileVoiceBridge and MobilePushBridge implementations with synthetic records in MobileTestBackend. Host.swift drives the server-side WS scheduler. A separate smoke case pairs against MobileGateway itself.
- `relay-lab.mjs` imports the real Node service, binds two ephemeral loopback ports and enables queue delivery. RelayTransportClient requires WSS on public relay URLs. Locally it uses the public LAN initializer with a query-free path containing the routing ID. The TCP proxy maps the upgrade request to the real client room. The Mac uses the relay host endpoint directly. Encrypted WS frames remain opaque. The proxy can lose whole receipts, cut halfway through a frame, interrupt sockets and delay traffic.
- `codex-fixture.mjs` runs as an independent loopback process. It accepts resampled 24 kHz PCM, verifies chunk sizes and emits synthetic Codex protocol messages and PCM. The test verifies the digest of received audio. No app UI, external model, Apple service, device Keychain or physical audio device is needed.
- `report.py` checks the measurements against server and proxy evidence and builds an offline HTML page with a searchable operation ledger. Its nearest-rank percentiles include the sample size. For small samples p95 and p99 can both be the maximum.

## Counting and timing

The current iPhone app displays non-private memories. Private memories are viewed on the Mac. A Mac can revoke an existing legacy grant. Suites A and C inject such a grant into a disposable test registry to exercise the legacy RPC boundary. These checks use signed synthetic requests and cover denied reads, invalid or replayed proof, session isolation, lease expiry and private data exclusion from persistent queues. They do not exercise an iPhone unlock screen or a biometric sensor.

| Suite | Operations | Verification |
| --- | ---: | --- |
| A | 53 | Mac and iOS check Node fixtures, live QR and signed reauthentication, two desks and three phones, legacy lease boundaries, permissions, encrypted push and revoke. |
| B | 110 | Thirty disjoint and 25 conflicting edits with a barrier after WS arrival, 35 lost-receipt cases and 20 interleavings. Actual committed records and replay receipts are checked independently. |
| C | 69 | Offline writes, draft decisions, volatile legacy private RPCs, mid-frame cut, process restart, host sleep, ring compaction, event reordering and reconnect UI timing. |
| D | 110 | 105 seeded turns plus five timed controls with actual socket interruption, real waits and fresh signed sessions. |
| E | 15 | Each workflow uses a distinct Mac with two devices. One device stays online while the other crosses a measured four-second interruption. The result is verified through both phones and three Work pagination directions. |

One scenario or operation contributes one row. Individual assertions, retries and network packets are excluded. C records the act of queueing each mutation, then verifies FIFO and stale holds in separate aggregate operations. B checks exact typed snapshots after delta processing for field edits. Interleaved workflows check incremental changes, then rehydrate to include derived daily reviews and server ordering.

The three-hop matrix schedules media upstream before sending over the real relay, and downstream after decryption before delivery into the Core pipeline. Each series of 20 media packets loses exactly 0, 1, 3 or 5, distributed across virtual links. The high-latency barge-in and slow-response groups use 1,200 to 2,500 ms RTT. Virtual time drives 3 to 5 second blackout windows, simulated Wi-Fi to cellular changes and 5 to 30 second thinking. The five additional controls physically delay the client WS path in both directions and the final HTTP hop. The report separates time to receive PCM from time to play it.

A zero-millisecond local interruption is an ordering guarantee at the current pipeline tick. The synchronous stop callback must run before the outbound message, with no network wait. Actual elapsed callback time is measured separately in milliseconds. The audio hardware stop time and public internet performance are unmeasured.

## Evidence and limits

The relay process captures combined stdout and stderr across restarts in `relay.log`. The observer serializes actual live PushRooms records after registration, send and drain into `storage.bin`. The client appends each original pending response to `pending.ndjson`. The Swift runner checks every captured byte for synthetic markers, pairing codes and push keys. Outbox reads compare file content with the private sentinel and decode the persisted queue to check that private entries were excluded. These checks cover application data paths and sampled files. They cannot certify system-wide forensic erasure.

`faults.ndjson` contains per-process proxy counters, `inputs.json` lists input digests and `measurements.json` contains raw observations. Temporary identities and host state are removed when the run ends. The client, relay and native services use real protocol code. Codex responses, Work execution, task transitions, legacy attestation timestamps and mobile hardware events are simulations. Push delivery ends at queue retrieval and authenticated Core decryption.
