# 在连接器里测试 Hook

[English](hooks.md) · [注册接口](../macOS/Jarvis/JarvisHooks.swift) · [模型输入处理](../macOS/Jarvis/WorkBridge.swift)

打开 **连接器 → Hook**。

- **隐私过滤**保留原有的配对、来源、历史重检和本机 HTTP 接口。由用户单独启用，设置随原配置保存。开启下方测试不会替你开启、关闭或重置过滤服务。
- **Hook 测试**按需开启。可以切换到其他页面进行操作，再回来展开“各 Hook 触发次数”。“停止测试”关闭本次测试，“清空计数”只清除统计。重启 Jarvis 后测试开关和计数自动重置。

## 测试流程

1. 打开“模型输入”，点击“运行样例”。内置文字 `Jarvis Hook sample` 只通过本机处理链，不发起模型请求。没有安装自定义处理器时，样例会原样通过。
2. 打开“首页对话”和“首页工具”，发起一次普通文字请求。开始和结束各计一次，发送前按回合计数，Work 回传可以增加回合数。只有请求实际调用了首页动态工具时才有工具事件。
3. 打开“记忆变化”，编辑一条非私密的活跃记忆。首次读取建立基线，连续更新可能合并。打开 Dreaming 测试只观察整理过程，不会启动整理或重放历史。
4. 停止测试后，新请求恢复原有路径。已开始的模型回合保留该回合捕获的文本处理器，防止中途改用原始文本。测试面板只在内存保留计数，不显示或保存正文。

## 统一接口

可信 Swift 代码继续使用 `JarvisHookRegistry.shared.register(point:id:handler:)`。同一位置的同一 ID 替换原处理器，按 ID 注销。组件可以提前注册，新增的测试入口只有用户开启后才生效。原有的连接器、Work 和 Dreaming 接口保持兼容。隐私过滤 HTTP 端口不会开放新的文本或事件读取权限。

| 分类 | 标识 | 触发范围 |
|---|---|---|
| 模型输入 | `model.input` | 组装后的提示词、显式目标与历史、部分动态工具回包 |
| 首页对话 | `chat.started` · `chat.before_send` · `chat.finished` | 一次首页请求及其回合，按请求 ID 配对起止 |
| 首页工具 | `home.tool.started` · `home.tool.finished` | 已声明并通过去重的首页动态工具。成功标记表示本地执行结果 |
| 记忆变化 | `memory.changed` | 桌面主库的活跃非私密快照变化，不提供正文或记录 ID |
| Dreaming | `dream.before_pass` · `dream.after_commit` | 增量准备和新批次提交。沿用原提交点，跳过回放、重复回执和回滚 |
| Work | `work.before_dispatch` · `work.after_result` | 任务派发和执行结果 |
| 连接器 | `connector.before_store` · `connector.after_sync` | 原生来源的 Swift 同步路径。Python 连接器另有入库过滤，面板不汇总 Python 进程的计数 |

下面的开发示例仅改写固定测试文字。按需在测试构建中注册，生产环境默认没有此规则。

~~~swift
let hooks = JarvisHookRegistry.shared
await hooks.register(point: .modelInput, id: "sample") { payload in
    var edited = payload
    if payload.body == Data("Jarvis Hook sample".utf8) {
        edited.body = Data("Sample passed".utf8)
    }
    return edited
}
// 完成测试后移除示例
await hooks.unregister(point: .modelInput, id: "sample")
~~~

`model.input` 可以读到明文。禁止将正文、处理异常或凭据写入日志。按顺序处理 UTF-8，抛错、空结果、无效文本、过长结果或超时会阻断相应字段，工具回包被拒时返回固定失败信息，已执行的工具操作不会撤销。默认每个字段给整条链 5 秒，处理器需要配合取消。普通文本上限为 512,000 字节，Dreaming 上限为 489,999 字节。

该接口覆盖首页、记忆聊天、Work 回传、直接远程 Work 文本、桌面转发以及使用相应适配器的后台请求。图片、独立文件上传、实时语音引导、独立 MCP、配对节点直发及 Dreaming 外部语料文件有独立路径。

新增观察事件只含元数据。按观察者 ID 使用独立队列，最多缓存 128 项，拥堵时丢弃新事件并计数。不要依赖观察事件进行可靠任务调度或权限控制。

离线检查可运行 `bash macOS/Tools/check-filter-server.sh` 和 `bash macOS/Tools/check-assistant.sh --hooks-only`。
