# Lifecycle hooks

[简体中文](lifecycle-hooks.zh-CN.md) · [Event definitions](../macOS/Jarvis/JarvisStore.swift) · [Delivery](../macOS/Jarvis/EventBus.swift) · [Tests](../macOS/Tools/LifecycleHookChecks.swift)

Use these hooks to observe accepted Home requests, public memory changes, committed Dreaming batches and scoped Home tools. An observer cannot change a prompt, reject an action or grant access. The desktop starts with a no-op sink. No worker, memory subscription or plugin process starts by default.

## Count completed Home requests

In a trusted build, put the following in [JarvisDesktop.main](../macOS/Jarvis/JarvisApp.swift) immediately before `DesktopUI.main()`. This keeps CLI, MCP and recovery launches out of the subscription.

```swift
let bridge = PluginBridge(capacity: 128)
bridge.bus.subscribe(to: [.chatFinished]) { notification in
    if case .homeRequestFinished(_, .succeeded) = notification.event {
        print("Home request completed")
    }
}
JarvisStore.eventSink = bridge.bindOnce(to:)
```

The desktop binds the main library on appearance. The method reference keeps the bridge alive. A handler runs off the main actor. Use a main-actor task for UI work. Keep shared state thread-safe and avoid capturing the bridge strongly in its own handlers.

## Events

Each `EventBus.Notification` has an independent `eventID` (UUID), `occurredAt` (Date) and `event` (a `JarvisEvent`). Use `notification.event.name.rawValue` for the event name. IDs in the payload have a different purpose.

| Name | Swift payload | When it fires |
| --- | --- | --- |
| `chat.started` | `.homeRequestStarted(id: UUID)` | Home accepted the request after validation. |
| `chat.finished` | `.homeRequestFinished(id: UUID, status: RequestStatus)` | The same outer request exits, including cancellation. Work callbacks stay within the pair. |
| `memory.changed` | `.memoryChanged` | The active, non-private snapshot of the bound library changed. No record IDs or bodies. |
| `dream.batchCommitted` | `.dreamBatchCommitted(id: UUID, stage: String)` | A new non-replay transaction returned successfully. The ID is the receipt ID. Each page can commit independently. |
| `home.tool.started` | `.homeToolStarted(id: UUID, name: String)` | A declared dynamic tool reaches the in-process Home host. Jarvis assigns a fresh call ID. |
| `home.tool.finished` | `.homeToolFinished(id: UUID, success: Bool)` | The host returns for that call, including a failed invocation. |

`JarvisEvent.RequestStatus` is `succeeded` when a current request ends normally without a storage problem, `cancelled` for a cancelled task and `incomplete` for other exits. A cancelled request can finish after the next one starts. Match by request ID.

[PluginBridge](../macOS/Jarvis/PluginBridge.swift) takes the first memory snapshot as a baseline. Rebinding the same instance is harmless. Switching libraries cancels the old observation. The worker compares the latest snapshot with the prior visible one. Rapid writes can coalesce. Moving a record into or out of visibility changes that snapshot. Shadow writes and rolled-back changes never reach the main subscription. The event cannot distinguish a merge from a deletion. [DreamPass.install](../macOS/Jarvis/DreamPass.swift) skips saved receipts, replay and failed commits. A batch receipt only covers its own page.

[WorkRPC](../macOS/Jarvis/WorkRPC.swift) checks the thread, turn and duplicate calls before [ChatHost.invoke](../macOS/Jarvis/ChatHost.swift). The host counts only declared names, including calls that later fail argument validation. The call ID is local and independent of any provider string. Schedule confirmations, team commands, provider-native tools, independent Work, separate MCP processes and the dedicated Memory chat are outside this count.

## Delivery and shutdown

- `bridge.bus.subscribe(to:_:)` takes a set of `JarvisEvent.Name` values and a trailing throwing `@Sendable` closure. Keep the returned UUID to call `bridge.bus.unsubscribe(id)`. An empty set or stopped bus returns `nil`.
- Each observer has a bounded FIFO, 128 pending events by default. On overflow the newest delivery is dropped. `bus.dropped` counts drops across subscriptions. `bus.failures` counts thrown handler errors. A slow handler only blocks its own queue.
- Delivery is best effort. There is no persistence, retry, cross-observer ordering or shutdown flush. Unsubscribing discards pending deliveries. An already running callback may finish.
- Call `bridge.stop()` on the main actor to stop observation and all workers. Captured sinks become inert. For later bindings, restore `JarvisStore.eventSink = { _ in .noop }` or install a fresh bridge.
- No messages, memory text, tool arguments, results, paths or credentials are in the event payloads. This API is for trusted in-process Swift code. There is no external runtime or permission broker.

Run `bash macOS/Tools/check-assistant.sh --recovery-only` for isolated checks and `bash macOS/Tools/check-assistant.sh` for the multi-round mock Work flow. Both use synthetic data. After adding or removing Swift files, regenerate the Xcode project with `/usr/bin/python3 macOS/Tools/project.py`.
