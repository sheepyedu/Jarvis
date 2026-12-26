# Before sending text to a model

[简体中文](model-input-hooks.zh-CN.md) · [Swift API](../macOS/Jarvis/WorkBridge.swift) · [Synthetic tests](../macOS/Tools/ModelInputHookChecks.swift)

Use `ModelInputHooks` in a trusted Swift build to inspect, replace or reject outgoing text. The chain starts empty. Jarvis ships no redaction rules, classifier, external plugin loader or automatic protection.

## Try it with synthetic text

In [JarvisDesktop.main](../macOS/Jarvis/JarvisApp.swift), insert this before `DesktopUI.main()`, after the command-line and recovery exits. Rebuild, then send a Home question containing `DEMO_INPUT`. The local conversation keeps your question. The provider gets `DEMO_OUTPUT` in its place.

```swift
ModelInputHooks.install([{ context, text in
    guard context.source == .home, context.field == .prompt else { return text }
    return text.replacingOccurrences(of: "DEMO_INPUT", with: "DEMO_OUTPUT")
}])
```

Call `ModelInputHooks.install([])` to disable future turns. Each installation replaces the entire process-wide list. A turn captures its list once, including its goal fields and supported tool replies. A Work callback starts another turn. Different turns and tool calls may run concurrently.

## Contract

`ModelInputHooks.Hook` is `@Sendable (ModelInputHooks.Context, String) async throws -> String?`. The context provides `source`, `provider` (a `WorkAgent`), `field` and `hasImages`. Return the incoming string to continue unchanged. Return replacement text to pass it to the next hook. The hooks run in array order. Preserve the structure of any JSON you edit.

Returning `nil`, returning an empty string, throwing or exceeding the deadline stops the chain. A blocked prompt or goal prevents launch. A blocked tool reply becomes a failed result with the fixed text `Tool result unavailable`. The tool has already run. Hook errors are discarded and the original text is never used as a fallback on these paths. Existing local history, permissions and provider settings remain in effect.

The default deadline is five seconds for the chain per field. Set it with `install(hooks, timeout: .seconds(2))`. Cancellation is cooperative. Check cancellation in long loops and bound any I/O. A hook ignoring cancellation can delay return. Each replacement must fit 512,000 UTF-8 bytes, or 489,999 for Dreaming. Existing input checks still apply.

## Coverage

| Source | What reaches the hook |
| --- | --- |
| `.home`, `.memory`, `.workFeedback` | [HomeChat](../macOS/Jarvis/HomeChat.swift) supplies the assembled `.prompt` including available history, excerpts, inline text files and Work receipts before provider encoding. Codex compatibility fallback reuses that text. |
| `.work` | [WorkSession](../macOS/Jarvis/WorkView.swift) supplies local task text, history and expanded files before ACP escaping and internal collaboration instructions. Direct `WorkBridge.execute` calls with `assistant: false` also use this source. |
| `.desktop` | [NativeDestinations.relay](../macOS/Jarvis/NativeDestinations.swift) supplies the message before appending any receipt token. |
| `.dream` | [DreamHarness](../macOS/Jarvis/DreamHarness.swift) supplies each prompt before staging the run. |
| `.assistant` | `WorkBridge.ask` and assistant executions, including briefings and scheduled prompts. |

The default field is `.prompt`. New explicit Codex goals also supply `.goalObjective` and nonempty `.goalHistory`. The driver sends them separately. Goal control operations keep their identifiers. In-process Codex calls through [ChatHost.invoke](../macOS/Jarvis/ChatHost.swift) also supply `.toolResult` before the reply reaches the provider.

**Scope limits.** Hooks can see sensitive plaintext. Never log it or forward it to a remote service. This interface only covers the text above. Images, referenced files, existing provider threads, interactive answers and live steering, paired-node dispatch, native tools, separate MCP processes, Dreaming corpus/index files, connector ingestion and local storage have independent paths. A provider with file access can still open the originals. A future privacy feature must account for these paths separately.

Run `bash macOS/Tools/check-assistant.sh --recovery-only` on macOS with full Xcode. The mock provider checks the actual outgoing prompt and tool response without an account.
