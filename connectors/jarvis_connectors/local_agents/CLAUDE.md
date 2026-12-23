# 本机 Claude

[设置](ONBOARDING.md) · [实现](sources.py) · 验收

## 用户操作与权限

1. 确认 Claude Code 或 Claude 桌面工作模式在当前账号下产生过本地记录。选择本机 Claude，探测后确认是否刷新共享索引。仅保存在 claude.ai 云端的普通聊天不在范围内。
2. 允许本机读取器查看 `~/.claude/projects/` 的 JSONL 以及 `~/Library/Application Support/` 内 Claude 和 Claude-3p 的工作模式日志与会话映射。已关联的 Orca 对话可从本机 Orca 会话库按需读取。无需 API Key、网页 Cookie、登录令牌或完全磁盘访问。
3. 核对一个已知项目的会话 ID，按需查看一条消息。探测和同步只扫描本来源。可单独加入后台计划。旧版合并计划重新保存前保留原范围，清除整个共享索引会影响其他来源。见[任务管理](ONBOARDING.md)。

## 核验示例

在项目的 `connectors` 目录执行。命令会访问当前用户的本机记录。read 仅在确需核对原文时运行，私密内容可能保留在终端中。

```sh
.venv/bin/jarvis-claude probe
.venv/bin/jarvis-connect claude sync
.venv/bin/jarvis-claude status
.venv/bin/jarvis-claude list --limit 10
.venv/bin/jarvis-claude read '<会话 ID>' --limit 3
```

可用原生 UUID 或桌面会话标识读取。桌面别名关联原生记录后只计一次。
