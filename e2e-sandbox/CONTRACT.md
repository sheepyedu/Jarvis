# Jarvis E2E Testing Sandbox — Cross-Track Contract (v1.1)

The CLI, Swift overlay, local simulators and test runner share this contract. Use a fresh world for automated runs. Synthetic data stays in that world and evidence goes into a separate report directory.

## 1. Directory & Isolation Paths

- Repo / Local Root: `<repo-root>`
- Sandbox Root: `<repo-root>/e2e-sandbox`
- Built Sandbox App: `<repo-root>/e2e-sandbox/.build/JarvisSandbox.app`
- Sandbox Bundle ID: `local.jarvis.sandbox`
- Sandbox Cert CN: `Jarvis Sandbox Dev` (optional existing identity, otherwise ad-hoc signing. Only explicit `setup-cert` imports a new identity. Set `JARVIS_SANDBOX_SIGNING=adhoc` to avoid keychain lookup)
- Runtime Worlds Root: `~/Library/Application Support/JarvisSandbox/worlds` (override via `JARVIS_SANDBOX_ROOT`)
- A World directory `<world_dir>` contains:
  - `home/` — used as `HOME` and `CFFIXED_USER_HOME` for `JarvisSandbox.app`
  - `home/Library/Application Support/Jarvis/` — desktop, memory, dreaming, connectors, filter, remote, voice
  - `home/Library/Preferences/` — isolated `local.jarvis.sandbox.plist`
  - `home/.codex/` — isolated Codex profile
  - `home/remote-nodes/<node_name>/codex-home/` — simulated remote `CODEX_HOME` profiles + media files
  - `tmp/` — `TMPDIR`
  - `world.json` — metadata (`world_id`, `temporary`, `name`, `preset`, `created_at`, `description`, `default_permissions`, `default_clock_iso`)

## 2. Environment Variables Passed to `JarvisSandbox.app`

- `HOME=<world_dir>/home`
- `CFFIXED_USER_HOME=<world_dir>/home`
- `TMPDIR=<world_dir>/tmp/`
- `JARVIS_SANDBOX=1`
- `JARVIS_SANDBOX_WORLD=<world_name>`
- `JARVIS_SANDBOX_CONTROL_PORT=<int>` (default `0` -> auto-pick ephemeral port and write to `JARVIS_SANDBOX_CONTROL_FILE`)
- `JARVIS_SANDBOX_CONTROL_FILE=<world_dir>/tmp/app-control.json` (`{"port": N, "token": "...", "pid": P}`)
- `JARVIS_SANDBOX_SIM_URL=http://127.0.0.1:<sim_port>` (URL of `sandboxd` simulator control plane)
- `JARVIS_SANDBOX_SIM_TOKEN=<token>`
- `JARVIS_SANDBOX_AGENT_MODE=sim|real` (default `sim`)
- `JARVIS_SANDBOX_CLOCK_OFFSET_SEC=<float>` (optional initial offset)
- `JARVIS_SANDBOX_PERMS_JSON=<json>` (optional initial virtual permissions: `{"notifications":true,"disk":true,"calendar":true,"accessibility":true,"microphone":true}`)
- `JARVIS_SANDBOX_HEADLESS=0|1` (if `1`, keeps app usable in background without stealing focus)
- `PYTHON_KEYRING_BACKEND=keyring.backends.null.Keyring`
- `PYTHONDONTWRITEBYTECODE=1`

## 3. App Control HTTP API (`SandboxOverlay.swift`, `127.0.0.1:<port>`, `Authorization: Bearer <token>`)

All endpoints return JSON (`Content-Type: application/json`):

- `GET /v1/sandbox/health` -> `{"ok": true, "bundleId": "local.jarvis.sandbox", "pid": 123, "world": "..."}`
- `GET /v1/sandbox/state` -> `{"section": "...", "mode": "...", "chatId": "...", "chatCount": 3, "memoryCount": 12, "pending": null, "voicePhase": "idle", "voiceActive": false, "homeAccess": "full", "clockIso": "...", "clockOffsetSec": 0, "permissions": {"notifications":true,"disk":true,"calendar":true,"accessibility":true,"microphone":true}, "hudVisible": false}`
- State also reports `hasSheet`, `showSettings`, `firstPanel`, `chatEntryCount`, `lastEntryRole`, `storageProblem`, `voiceEngine`, `voiceTurnId`, `voiceReplyReady`, `dreamRunning`, `dreamStage`, `dreamIssue`, `dreamCursor`, `dreamInitialStart`, `dreamLastScan`, `dreamEntryCount`, `dreamRetryCount`, `dreamNextTrigger`, `dreamLastCheckSkip` `connectorsReady`, `filterPort` (only while listening), `filterListenerError` and `filterStorageError`. No transcript body is required in a state response.
- `POST /v1/sandbox/permissions` — body: partial or full `{"notifications":bool,"disk":bool,"calendar":bool,"accessibility":bool,"microphone":bool}` -> updates virtual permissions & triggers `SystemPermissionStatus.shared.refresh()` + `VoiceSettings.shared.refreshMicPermission()`, returns updated `permissions`.
- `POST /v1/sandbox/clock` — body: `{"offsetSec": float}` OR `{"iso": "2026-12-27T22:00:00+08:00"}` OR `{"advanceSec": float}` OR `{"reset": true}` -> updates virtual clock, returns `{"clockIso": "...", "clockOffsetSec": ...}`.
- `GET /v1/sandbox/notifications` -> `{"deliveryCount": 1, "delivered": [{"id": "...", "title": "...", "body": "...", "at": "...", "userInfo": {...}}], "lastCheck": "..."}`
- `POST /v1/sandbox/notifications/click` — body: `{"id": "..."}` -> simulates user clicking delivered notification (triggers `DreamNotifications.shared.open(...)`), returns `{"ok": true}`.
- `POST /v1/sandbox/navigate` — body: `{"section": "jarvis|connectors|memory", "mode": "chat|todos|review|dream", "showSettings": bool, "newChat": bool, "hudVisible": bool}` -> navigates real SwiftUI state on `@MainActor`, returns updated state.
- `POST /v1/sandbox/chat/send` — body: `{"text": "...", "newChat": bool}` -> populates draft and submits via `app.send(...)` (or returns error if busy).
- `POST /v1/sandbox/chat/cancel` with `{}` cancels the selected pending Home chat only. An idle, mismatched or voice-owned chat returns 409.
- `POST /v1/sandbox/voice/event` — body: `{"action": "start|stop|bargeIn|toggleMute|injectFixture", "event": {...}}` -> drives `app.voice` cleanly for E2E voice testing.
- `POST /v1/sandbox/dream/trigger` — body: `{"kind": "check|scheduledCheck|noticeCheck"}` -> triggers Dreaming / notification check using the virtual clock. `check` requests a manual tick. `scheduledCheck` honors production due times and backoff. Inspect `started` and `skip`, wait for `dreamRunning` to clear and check receipts and durable history before declaring a pass.
- `GET /v1/sandbox/hooks` -> returns recent captured `JarvisHookRegistry` events (`[{"id": "...", "kind": "...", "at": "...", "summary": "..."}]`).
- `POST /v1/sandbox/screenshot` — body: `{"path": "<world_dir>/tmp/new.png"}` -> requires a new path directly in this world’s temporary directory. Captures the frontmost sheet or main `JarvisSandbox` window at 2x Retina PNG (even when offscreen/backgrounded), returns `{"ok": true, "path": "...", "width": W, "height": H, "scale": 2, "surface": "sheet|main"}`.
- `POST /v1/sandbox/quit` -> cleanly shuts down `JarvisSandbox.app`.

## 4. Simulator Control Plane (`sandboxd`, `e2e-sandbox/simulators/control.py`, `127.0.0.1:<port>`)

- Writes runtime manifest `<world_dir>/tmp/sandboxd.json`: `{"pid": PID, "port": N, "url": "http://127.0.0.1:N", "token": "...", "subsystems": {"connectors_url": "...", "remote_nodes": [...], "filter_client": {...}, "agent_shim_dir": "..."}}`
- Endpoints (`Authorization: Bearer <token>` on `/v1/*`; `/` serves lightweight HTML control dashboard):
  - `GET /v1/status` -> status of all subsystems (agents, connectors, remote cluster, privacy filter, voice bus, clock, chaos, recent events).
  - `POST /v1/inject/message` -> `{"source": "feishu|wecom|notion|gmail|github|wechat|codex|remote-codex|just-press-record", "sender": "...", "title": "...", "text": "...", "sensitive": bool}`
  - `POST /v1/agents/mode` -> `{"mode": "sim|real", "script": [...], "fault": null|"quota"|"404"|"slow"|"crash", "steerAccept": bool}`
  - `POST /v1/remote/chaos` -> `{"node": "gpu-1|dev-1|all", "action": "online|offline|latency|drop", "latencyMs": int, "durationSec": float}`
  - `POST /v1/filter/mode` -> `{"mode": "allow_all|drop_sensitive|drop_all|offline|timeout_504", "sensitiveKeywords": [...]}`
  - `POST /v1/voice/clip` -> `{"scenario": "normal|mid_pause|noise_knock|echo|stop_cmd|steer_followup", "text": "..."}` -> generates WAV/PCM clip and returns path + metadata.
  - `GET /v1/events` -> returns unified audit log of simulator events.
  - Filter requests use the current app’s bound port only after it matches the configured endpoint. An old mirror or unbound port is never sufficient.
  - The simulator checks world, PID and bundle identity. A simulation-only launch rejects switching to real agents. Scripted Dream calls may only start the built sandbox binary in its isolated Dream workspace. MCP completion uses the actual stdio server.
  - Timed outages automatically recover. Untimed offline and latency settings last until changed. The simulated node launcher requires macOS sandbox-exec and fails closed if it is unavailable.
  - `POST /v1/shutdown` -> cleanly stops all child daemons & proxies.

## 5. Strict Release Security Boundary

- ALL sandbox seams inside `macOS/Jarvis/*.swift` MUST be enclosed in `#if JARVIS_SANDBOX ... #endif`.
- `macOS/Tools/project.py` Debug & Release targets MUST NEVER define `JARVIS_SANDBOX`.
- `connectors/tools/check_distribution.py` MUST verify that Release `MemoraX Work.app` contains zero `JARVIS_SANDBOX` / `JarvisSandbox` / `local.jarvis.sandbox` artifacts or identifiers.


## 6. Results and verification

Each invocation creates private evidence in a fresh directory. The runner persists `report.json`, `report.md` and `report.html` after each scenario. Accept a release run only when the process exited 0, `completed` is true, `summary.passed == expected`, and partial, failed and skipped counts are zero. Use `--strict` and an explicit `--release-app` with the intended app or ZIP. The sandbox and production executable hashes refer to different artifacts. A skipped binary audit cannot certify a release.

Controls use separate per-process loopback credentials. These are development tools, not a security boundary around a real signed-in agent. Do not publish control manifests, hybrid profiles or screenshots containing private data.
