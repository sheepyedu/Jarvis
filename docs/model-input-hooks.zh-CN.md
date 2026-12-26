# 发送给模型前的文本钩子

[English](model-input-hooks.md) · [Swift 接口](../macOS/Jarvis/WorkBridge.swift) · [合成数据测试](../macOS/Tools/ModelInputHookChecks.swift)

可信的 Swift 代码可以用 `ModelInputHooks` 检查、替换或拒绝外发文本。默认没有注册任何钩子。Jarvis 没有内置脱敏规则、分类模型或外部插件加载器，安装这个版本本身不会自动保护隐私。

## 用合成文本试一次

在 [JarvisDesktop.main](../macOS/Jarvis/JarvisApp.swift) 的命令行和恢复分支返回后、`DesktopUI.main()` 之前加上以下代码，重新构建。在首页发送含 `DEMO_INPUT` 的问题。本地对话保留原文，提供方收到的对应内容会变成 `DEMO_OUTPUT`。

```swift
ModelInputHooks.install([{ context, text in
    guard context.source == .home, context.field == .prompt else { return text }
    return text.replacingOccurrences(of: "DEMO_INPUT", with: "DEMO_OUTPUT")
}])
```

调用 `ModelInputHooks.install([])` 可以关闭后续回合的钩子。每次安装都会替换整个进程的列表。每个回合只读取一次配置，同一回合的目标字段和已接入的工具回包复用这份配置。Work 回传会开启下一回合。不同回合和工具调用可能并发执行。

## 接口约定

`ModelInputHooks.Hook` 的类型是 `@Sendable (ModelInputHooks.Context, String) async throws -> String?`。上下文提供 `source`、`provider`（类型为 `WorkAgent`）、`field` 和 `hasImages`。返回原文表示放行，返回新文本表示替换。钩子按数组顺序执行，前一步的输出交给下一步。修改 JSON 时请保留原有结构。

返回 `nil`、返回空字符串、抛错或超时都会中止处理。提示词或目标被拒绝时，客户端不会启动。工具回包被拒绝时，提供方只收到失败标志和固定文本 `Tool result unavailable`，已经执行的工具操作仍然生效。这些路径会丢弃钩子的异常内容，不会回退发送原文。原有本地历史、权限和提供方设置保持不变。

每个字段的整条处理链默认有五秒时间，可用 `install(hooks, timeout: .seconds(2))` 调整。Swift 采用协作式取消，请在长循环里检查取消状态并限制 I/O 等待时间。忽略取消的处理器会延迟返回。每次替换结果的 UTF-8 长度最多为 512,000 字节，Dreaming 最多为 489,999 字节。原有输入校验仍然有效。

## 覆盖范围

| 来源 | 钩子收到的内容 |
| --- | --- |
| `.home`、`.memory`、`.workFeedback` | [HomeChat](../macOS/Jarvis/HomeChat.swift) 在提供方编码前交出组装好的 `.prompt`，包含本轮可用的历史、记忆摘录、内联文本附件和 Work 回执。Codex 切换到兼容路径时复用处理后的文本。 |
| `.work` | [WorkSession](../macOS/Jarvis/WorkView.swift) 在 ACP 转义和添加内部协作指令前交出本地任务、历史和展开的附件。直接调用 `WorkBridge.execute` 且 `assistant: false` 时也使用这一来源。 |
| `.desktop` | [NativeDestinations.relay](../macOS/Jarvis/NativeDestinations.swift) 在添加回执标记前交出消息。 |
| `.dream` | [DreamHarness](../macOS/Jarvis/DreamHarness.swift) 在准备执行目录前交出每次请求的提示词。 |
| `.assistant` | `WorkBridge.ask` 和助手执行路径，包括简报和定时任务的提示词。 |

默认字段为 `.prompt`。新建显式 Codex 目标时，驱动还会单独发送 `.goalObjective` 和非空的 `.goalHistory`，钩子分别处理这些字段。目标控制命令保留原标识。Codex 通过进程内 [ChatHost.invoke](../macOS/Jarvis/ChatHost.swift) 调用的动态工具还会在回复提供方前交出 `.toolResult`。

**边界说明**　钩子能读取敏感明文，请勿记录原文或转发到远端服务。接口只覆盖上表的文本。图片、引用文件、提供方已有会话、交互问答和实时引导、配对节点转发、原生工具、独立 MCP 进程、Dreaming 语料与索引文件、连接器入站和本地存储各自有独立路径。有文件访问权限的提供方仍可能打开原文件。后续实现隐私功能时需要分别处理这些路径。

在安装完整 Xcode 的 Mac 上运行 `bash macOS/Tools/check-assistant.sh --recovery-only`。模拟客户端会检查实际收到的提示词和工具回包，无需登录。
