# 本机 Antigravity（反重力）

[设置](ONBOARDING.md) · [实现](sources.py) · 验收

## 用户操作与权限

1. 在本机桌面版或 CLI 中产生会话，确认可用的本地工作记录。选择 Antigravity，探测后确认是否刷新共享索引。无需填写 Google 密码、Cookie 或模型 API 密钥。
2. 允许本机读取器查看 `~/.gemini/antigravity/` 和 `~/.gemini/antigravity-cli/` 下的会话摘要、搜索索引和会话文件路径。已有 Orca 关联时可按需从本机 Orca 会话库补读。常规接入无需完全磁盘访问。
3. 在列表核对原生会话 ID，按需试读。用 `--all` 区分仅有元数据的记录。探测和同步只扫描本来源。可单独加入后台计划。旧版合并计划重新保存前保留原范围，清除整个共享索引会影响其他来源。见[任务管理](ONBOARDING.md)。

## 核验示例

本机搜索索引中的 user_body 与 agent_body 按 UTF-8 字节位置拆分，按步骤号合并和翻页。未给出单条消息时刻时 at_ms 为空。索引可能滞后、截断或省略步骤，原始执行轨迹、工具和文件不会导入。

在项目的 `connectors` 目录执行。命令会访问当前用户的本机记录。read 仅在确需核对原文时运行，私密内容可能保留在终端中。

```sh
.venv/bin/jarvis-antigravity probe
.venv/bin/jarvis-connect antigravity sync
.venv/bin/jarvis-antigravity status
.venv/bin/jarvis-antigravity list
.venv/bin/jarvis-antigravity list --all
.venv/bin/jarvis-antigravity read '<原生 ID>' --limit 5
.venv/bin/jarvis-antigravity read '<原生 ID>' --via orca --limit 5
```

按原生 ID 合并两个索引的同名记录，可读条目优先。默认使用原生索引，缺少原生文本且已关联 Orca 时转到其当前对话。只有来自 Orca 的会话无法使用 --via native。
