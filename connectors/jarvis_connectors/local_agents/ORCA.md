# 本机 Orca

[设置](ONBOARDING.md) · [实现](sources.py) · 验收

## 用户操作与权限

1. 先在当前 Mac 用户下使用 Orca，确认要查看的会话在本机有记录。选择本机 Orca，探测后确认是否刷新共享索引。无需提供 Orca 配对码、账号密码或 API 密钥。
2. 允许本机读取器只读访问 `~/Library/Application Support/orca/agent-session-domain.db`。常规接入无需完全磁盘访问。范围限 Codex、Claude、Antigravity 提供方的当前会话代次中的可见主对话。其他模型、终端回放、工作树内容、队列、工具输出和已清除分支不纳入。
3. 核对列表中的已知会话，需要时用会话 ID 试读一条。清单仅保留引用，正文按需从原处读取。本项不连接远端。已授权远端的 Codex 关联记录仍由 [Codex 连接器](../codex/ONBOARDING.md)按需访问。

**共享范围**　探测和同步只扫描本来源。可单独加入后台计划。旧版合并计划重新保存前保留原范围，清除整个共享索引会影响其他来源。见[任务管理](ONBOARDING.md)。

## 核验示例

在项目的 `connectors` 目录执行。命令会访问当前用户的本机记录。read 仅在确需核对原文时运行，私密内容可能保留在终端中。

```sh
.venv/bin/jarvis-orca probe
.venv/bin/jarvis-connect orca sync
.venv/bin/jarvis-orca status
.venv/bin/jarvis-orca list --limit 10
.venv/bin/jarvis-orca read 'orca_session_id:<会话 UUID>' --limit 3
```

可从 list 取得 id，也可使用 Orca 复制的会话 ID。origin 区分提供方，native_id 指向当前采用的原生线程。会话关系变化后会拒绝旧映射，请刷新后重新确认。
