# Testing hooks in Connectors

[中文](hooks.zh-CN.md) · [Registry](../macOS/Jarvis/JarvisHooks.swift) · [Model input](../macOS/Jarvis/WorkBridge.swift)

Open **Connectors → Hook**. **Privacy filter** keeps the existing local HTTP service, pairing, source selection and recheck settings. **Hook tests** are independent and start off at launch. Turning them on or stopping them leaves the privacy filter unchanged.

Enable **Model input** and select **Run sample** to send the fixed text `Jarvis Hook sample` through the local chain without invoking a model. The text passes unchanged unless a trusted handler is installed. Enable individual event groups, use the app, then expand **Counts by hook**. Stop tests when finished. Counters are in memory only. Quitting resets tests and counts. A turn in progress retains the input chain captured at its start.

| Group | Points | Coverage |
|---|---|---|
| Model input | `model.input` | Prompts, explicit goals and their history, supported tool replies |
| Home chat | `chat.started`, `chat.before_send`, `chat.finished` | One start and finish per request and one pre-send per turn, including Work feedback |
| Home tools | `home.tool.started`, `home.tool.finished` | Declared, deduplicated dynamic calls. Success reflects local execution, even if a later input handler blocks the result |
| Memory | `memory.changed` | Changes to active, non-private records in the live desktop library. The initial baseline is silent and rapid updates can coalesce |
| Dreaming | `dream.before_pass`, `dream.after_commit` | Incremental preparation and committed batches. Replays, reused receipts and rollbacks are skipped |
| Work | `work.before_dispatch`, `work.after_result` | Dispatch and results |
| Connectors | `connector.before_store`, `connector.after_sync` | Native Swift sources. Separate Python ingest filtering retains its own statistics |

Use the existing `JarvisHookRegistry.shared.register(point:id:handler:)` in trusted Swift builds. Registering the same ID at the same point replaces its handler. Remove it with `unregister(point:id:)`. See the [sample](hooks.zh-CN.md) for a fixed-text transformation. Newly added points require explicit test opt-in. Existing registrations continue to work. No new access to text or events is exposed over the privacy filter HTTP port.

Model handlers process sensitive UTF-8 text in order. Never log it or send it elsewhere. Throwing, empty or invalid output, excessive size and timeouts block that field. Tool side effects remain in effect. The cooperative deadline is five seconds per field. Results must fit in 512,000 bytes or 489,999 for Dreaming. The text adapter covers Home, memory chat, direct Work text including remote Work, feedback, desktop relay and supported background prompts. Images, file uploads, live voice steering, separate MCP processes, direct paired peers and external Dreaming corpora have separate paths.

Metadata observations use a bounded queue per subscriber ID with a default capacity of 128. Overflow drops new deliveries and increments a counter. Use these events for diagnostics only.

Run `bash macOS/Tools/check-filter-server.sh` and `bash macOS/Tools/check-assistant.sh --hooks-only` for isolated checks.
