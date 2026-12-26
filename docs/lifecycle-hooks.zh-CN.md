# 生命周期钩子

[English](lifecycle-hooks.md) · [事件定义](../macOS/Jarvis/JarvisStore.swift) · [投递实现](../macOS/Jarvis/EventBus.swift) · [测试](../macOS/Tools/LifecycleHookChecks.swift)

这些钩子用来观察首页请求、可见记忆变化、Dreaming 批次提交和指定的首页工具调用。观察者不能改写提示词、拒绝操作或授予权限。桌面端默认使用空接收器，不启动后台消费者、记忆订阅或插件进程。

## 记录正常完成的首页请求

在可信构建中，把下面的代码放到 [JarvisDesktop.main](../macOS/Jarvis/JarvisApp.swift) 的 `DesktopUI.main()` 前。命令行、MCP 和恢复入口都已在此之前返回。

```swift
let bridge = PluginBridge(capacity: 128)
bridge.bus.subscribe(to: [.chatFinished]) { notification in
    if case .homeRequestFinished(_, .succeeded) = notification.event {
        print("首页请求已完成")
    }
}
JarvisStore.eventSink = bridge.bindOnce(to:)
```

桌面窗口出现时会绑定主记忆库，方法引用会持有桥接器。回调在主执行器之外运行，更新界面时请切回主执行器。共享状态需要同步，避免在回调中强引用桥接器自身。

## 事件表

每个 `EventBus.Notification` 都有独立的 `eventID`（UUID）、`occurredAt`（Date）和 `event`（类型为 `JarvisEvent`）。可用 `notification.event.name.rawValue` 读取事件名。下表中的 ID 用于关联业务操作。

| 事件名 | Swift 负载 | 触发时机 |
| --- | --- | --- |
| `chat.started` | `.homeRequestStarted(id: UUID)` | 首页校验通过，接受一条请求。 |
| `chat.finished` | `.homeRequestFinished(id: UUID, status: RequestStatus)` | 同一个外层请求退出，包括取消。多次 Work 回传共用这一对事件。 |
| `memory.changed` | `.memoryChanged` | 绑定库中活跃且非私密的记忆快照发生变化，不携带记录 ID 或正文。 |
| `dream.batchCommitted` | `.dreamBatchCommitted(id: UUID, stage: String)` | 非回放的新事务成功返回。ID 为回执 ID，每一页可以单独提交。 |
| `home.tool.started` | `.homeToolStarted(id: UUID, name: String)` | 已声明的动态工具进入首页进程内执行入口。Jarvis 为这次调用分配新的 ID。 |
| `home.tool.finished` | `.homeToolFinished(id: UUID, success: Bool)` | 同一次调用返回，包括执行失败。 |

`JarvisEvent.RequestStatus` 有三种取值。当前请求正常结束且存储无异常时为 `succeeded`，任务被取消时为 `cancelled`，其余退出情况为 `incomplete`。旧请求的取消通知可能晚于新请求的开始通知，请按请求 ID 配对。

[PluginBridge](../macOS/Jarvis/PluginBridge.swift) 只把首份记忆快照用作基线。重复绑定同一个实例不会增加订阅，切换库会解除旧订阅。后台任务对比最近一次可见快照和最新快照。连续写入可能合并，记忆进入或离开可见范围也会改变快照。临时副本和回滚写入不会发布到主库订阅。该事件无法区分合并与删除。[DreamPass.install](../macOS/Jarvis/DreamPass.swift) 会跳过历史回执、回放和失败事务。批次回执只代表该页已提交。

[WorkRPC](../macOS/Jarvis/WorkRPC.swift) 先校验线程和回合并去重，再进入 [ChatHost.invoke](../macOS/Jarvis/ChatHost.swift)。仅统计当前范围已声明的工具名，包括调用后参数校验失败的情况。调用 ID 由本地生成，独立于提供方传来的字符串。日程确认、团队指令、提供方原生工具、独立 Work、独立 MCP 进程和专用记忆对话均不在统计范围内。

## 投递与关闭

- 调用 `bridge.bus.subscribe(to:_:)` 时传入一组 `JarvisEvent.Name` 和一个可抛错的 `@Sendable` 尾随闭包。保留返回的 UUID，可用 `bridge.bus.unsubscribe(id)` 取消订阅。空集合或已关闭的总线会返回 `nil`。
- 每位观察者都有独立的先进先出队列，默认最多缓存 128 条。满时丢弃最新的一次投递。`bus.dropped` 记录所有订阅累计丢弃的次数，`bus.failures` 记录回调抛错次数。慢回调只会阻塞自己的队列。
- 事件尽力投递，不持久化、不重试，不保证不同观察者之间的顺序或退出前清空队列。取消订阅会丢弃待处理的事件，已经运行的回调可能继续完成。
- 在主执行器上调用 `bridge.stop()` 会解除记忆订阅并关闭所有消费者，之前捕获的接收器也会停止投递。后续绑定可恢复为 `JarvisStore.eventSink = { _ in .noop }`，或安装新的桥接器。
- 事件负载没有消息、记忆正文、工具参数、工具结果、路径或凭据。接口面向进程内可信 Swift 代码，不包含外部运行环境或权限管理器。

运行 `bash macOS/Tools/check-assistant.sh --recovery-only` 做隔离检查，运行 `bash macOS/Tools/check-assistant.sh` 覆盖多轮模拟 Work 回传。两者都使用合成数据。增删 Swift 文件后，用 `/usr/bin/python3 macOS/Tools/project.py` 重新生成 Xcode 工程。
