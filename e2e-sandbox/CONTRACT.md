# Jarvis E2E Testing Sandbox — Cross-Track Contract (v1)

All 4 parallel tracks MUST adhere strictly to this contract so Track 1 (App/Swift), Track 2 (Worlds/CLI), Track 3 (Simulators), and Track 4 (E2E Runner/Scenarios) integrate cleanly on the first build.

## 1. Directory & Isolation Paths

- Repo / Local Root: `<repo-root>`
- Sandbox Root: `<repo-root>/e2e-sandbox`
- Built Sandbox App: `<repo-root>/e2e-sandbox/.build/JarvisSandbox.app`
- Sandbox Bundle ID: `local.jarvis.sandbox`
- Sandbox Cert CN: `Jarvis Sandbox Dev` (self-signed local code-signing cert in login keychain; falls back to ad-hoc `-` with warning only if certificate creation is unavailable in CI)
- Runtime Worlds Root: `~/Library/Application Support/JarvisSandbox/worlds` (override via `JARVIS_SANDBOX_ROOT`)
- A World directory `<world_dir>` contains:
  - `home/` — used as `HOME` and `CFFIXED_USER_HOME` for `JarvisSandbox.app`
  - `home/Library/Application Support/Jarvis/` — desktop, memory, dreaming, connectors, filter, remote, voice
  - `home/Library/Preferences/` — isolated `local.jarvis.sandbox.plist`
  - `home/.codex/` — isolated Codex profile
  - `home/remote-nodes/<node_name>/codex-home/` — simulated remote `CODEX_HOME` profiles + media files
  - `tmp/` — `TMPDIR`
  - `world.json` — metadata (`name`, `preset`, `created_at`, `description`, `default_permissions`, `default_clock_iso`)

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
- `POST /v1/sandbox/permissions` — body: partial or full `{"notifications":bool,"disk":bool,"calendar":bool,"accessibility":bool,"microphone":bool}` -> updates virtual permissions & triggers `SystemPermissionStatus.shared.refresh()` + `VoiceSettings.shared.refreshMicPermission()`, returns updated `permissions`.
- `POST /v1/sandbox/clock` — body: `{"offsetSec": float}` OR `{"iso": "2026-12-27T22:00:00+08:00"}` OR `{"advanceSec": float}` OR `{"reset": true}` -> updates virtual clock, returns `{"clockIso": "...", "clockOffsetSec": ...}`.
- `GET /v1/sandbox/notifications` -> `{"delivered": [{"id": "...", "title": "...", "body": "...", "at": "...", "userInfo": {...}}], "lastCheck": "..."}`
- `POST /v1/sandbox/notifications/click` — body: `{"id": "..."}` -> simulates user clicking delivered notification (triggers `DreamNotifications.shared.open(...)`), returns `{"ok": true}`.
- `POST /v1/sandbox/navigate` — body: `{"section": "jarvis|work|connectors|memory", "mode": "chat|todos|review|dream", "showSettings": bool, "newChat": bool, "hudVisible": bool}` -> navigates real SwiftUI state on `@MainActor`, returns updated state.
- `POST /v1/sandbox/chat/send` — body: `{"text": "...", "newChat": bool}` -> populates draft and submits via `app.send(...)` (or returns error if busy).
- `POST /v1/sandbox/voice/event` — body: `{"action": "start|stop|bargeIn|toggleMute|injectFixture", "event": {...}}` -> drives `app.voice` cleanly for E2E voice testing.
- `POST /v1/sandbox/dream/trigger` — body: `{"kind": "check|noticeCheck"}` -> triggers Dreaming / notification check using current virtual clock.
- `GET /v1/sandbox/hooks` -> returns recent captured `JarvisHookRegistry` events (`[{"id": "...", "kind": "...", "at": "...", "summary": "..."}]`).
- `POST /v1/sandbox/screenshot` — body: `{"path": "/abs/path.png"}` -> captures the main `JarvisSandbox` window at 2x Retina PNG (even when offscreen/backgrounded), returns `{"ok": true, "path": "...", "width": W, "height": H}`.
- `POST /v1/sandbox/quit` -> cleanly shuts down `JarvisSandbox.app`.

## 4. Simulator Control Plane (`sandboxd`, `e2e-sandbox/simulators/control.py`, `127.0.0.1:<port>`)

- Writes runtime manifest `<world_dir>/tmp/sandboxd.json`: `{"port": N, "url": "http://127.0.0.1:N", "token": "...", "subsystems": {"connectors_url": "...", "remote_nodes": [...], "filter_client": {...}, "agent_shim_dir": "..."}}`
- Endpoints (`Authorization: Bearer <token>` on `/v1/*`; `/` serves lightweight HTML control dashboard):
  - `GET /v1/status` -> status of all subsystems (agents, connectors, remote cluster, privacy filter, voice bus, clock, chaos, recent events).
  - `POST /v1/inject/message` -> `{"source": "feishu|wecom|notion|gmail|github|wechat|remote-codex", "sender": "...", "title": "...", "text": "...", "sensitive": bool}`
  - `POST /v1/agents/mode` -> `{"mode": "sim|real", "script": [...], "fault": null|"quota"|"404"|"slow"|"crash", "steerAccept": bool}`
  - `POST /v1/remote/chaos` -> `{"node": "gpu-1|dev-1|all", "action": "online|offline|latency|drop", "latencyMs": int, "durationSec": float}`
  - `POST /v1/filter/mode` -> `{"mode": "allow_all|drop_sensitive|drop_all|offline|timeout_504", "sensitiveKeywords": [...]}`
  - `POST /v1/voice/clip` -> `{"scenario": "normal|mid_pause|noise_knock|echo|stop_cmd|steer_followup", "text": "..."}` -> generates WAV/PCM clip and returns path + metadata.
  - `GET /v1/events` -> returns unified audit log of simulator events.
  - `POST /v1/shutdown` -> cleanly stops all child daemons & proxies.

## 5. Strict Release Security Boundary

- ALL sandbox seams inside `macOS/Jarvis/*.swift` MUST be enclosed in `#if JARVIS_SANDBOX ... #endif`.
- `macOS/Tools/project.py` Debug & Release targets MUST NEVER define `JARVIS_SANDBOX`.
- `connectors/tools/check_distribution.py` MUST verify that Release `Jarvis.app` contains zero `JARVIS_SANDBOX` / `JarvisSandbox` / `local.jarvis.sandbox` artifacts or identifiers.
