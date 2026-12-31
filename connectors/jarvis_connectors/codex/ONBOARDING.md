# Codex 接入与使用

[连接指南](../../CONNECTORS.md) · 开发说明

## 首次设置

1. 在 MemoraX Work 中选择本机 Codex 或已有的 SSH 主机别名。需要当前系统用户可读的 Codex 历史文件或 Orca 会话库。本机使用默认家目录。无需提供 OpenAI 密钥、登录令牌、密钥文件、聊天压缩包或 Orca 配对码。
2. 远程需要能通过系统 SSH 非交互登录，已核对主机身份，远端有 Python 3.11+ 和 SQLite。先在系统 SSH 配置中完成授权与跳转设置。每个账户与实例使用独立别名。服务器更换时先核实主机和账号，避免沿用旧绑定。MemoraX Work 不修改 SSH 配置。
3. 探测时展示数量、工作目录范围和有无历史索引。确认后同步。当前每个来源按该系统用户的默认 Codex 注册表整体索引，包含归档和子线程，项目筛选只影响显示。共享服务器应使用用户自己的专用系统账号。
4. 仅本机可单独开启后台刷新。远端每次同步或读正文均由用户按需触发。在软件中应把“查看本机缓存的远端清单”和“连接远端读取原文”设为两个动作。页面中的消息和路径可能含敏感信息，不要将原文或输出提交到日志。

## 用户授权与范围

| 方式 | 授权对象和用途 | 关闭或撤销 |
|---|---|---|
| 本机 | 允许本机读取器查看当前用户 `~/.codex` 下的线程登记、路径和按需读取的会话历史，以及已存在的 Orca 会话库。只保存定位信息。常规接入无需完全磁盘访问、OpenAI 账号授权或 Work 的完全访问模式 | 不再发起手动读取。可选的登录后定时任务需另行 `pause`。清除引用见下文 |
| 远程，按需 | 用户明确选择已有 SSH 别名，确认允许该系统账号执行一次 Python 读取程序并返回索引或指定会话内容。凭据由系统 SSH 管理。未启用代理转发、远程安装或后台计划 | 停止远程请求，必要时在主机端撤销对应 SSH 访问。清除本地索引不会撤销 SSH 凭据 |

首次核验时核对 `status` 中的来源和刷新时间，再从 `list` 找一条熟悉的记录。只有要确认正文可读时才执行 `read`，路径存在并不保证原文仍可恢复。

## 操作示例

从 connectors 目录执行。以下先验证本机。仅在需要远端时，将 SSH_ALIAS 换成已核对的 SSH 别名，首次运行前确认主机指纹已保存在当前用户的 SSH 配置中。

```sh
.venv/bin/jarvis-connect codex probe
.venv/bin/jarvis-connect codex sync
.venv/bin/jarvis-connect codex status
.venv/bin/jarvis-connect codex list --project "MemoraX Work" --limit 5
.venv/bin/jarvis-connect codex files --limit 5
```

对已明确授权的远端单独操作。首次执行 probe、sync 会连接该主机，list、status 只查询保存在本机的索引。

```sh
.venv/bin/jarvis-connect codex probe --host SSH_ALIAS
.venv/bin/jarvis-connect codex sync --host SSH_ALIAS
.venv/bin/jarvis-connect codex list --host SSH_ALIAS --orca
.venv/bin/jarvis-connect codex status --host SSH_ALIAS
```

需刷新时执行 `jarvis-connect codex sync`。远端显式使用 `jarvis-connect codex sync --host SSH_ALIAS`。第一次使用时可先将 sync 换为 probe。下面命令会输出指定会话正文，ID 替换为 list 的 id 或 orca_sessions 中的值。

```sh
.venv/bin/jarvis-codex read '<线程 ID>' --limit 5
.venv/bin/jarvis-codex read '<Orca 会话 ID>' --host SSH_ALIAS --via orca --limit 5
```

- auto 优先读匹配的 Orca 当前会话，`--via codex` 强制读取原生历史。一个线程关联多个 Orca ID 时，请指定其中一个。
- `--after` 使用上一页的 next，null 表示这次没有更多消息。每页最多 50 条，每条最多 4,000 字符，默认 10 条、每条 1,000 字符。长消息返回 next_char。续读该条时指定 `--limit 1 --after <position减一> --skip-chars <next_char>`，保持同一 ID 和来源。时间单位为 Unix 毫秒，时间缺失保持为空。
- `deploy` 启用或更新本机 20 分钟任务，`check-background` 触发一次实际刷新，`pause` 停止调度，`resume` 恢复。手动命令仍可按需执行。后台命令不接收主机参数。
- `forget --host SSH_ALIAS --confirm` 只清除该别名的 MemoraX Work 引用。本机 forget 会先暂停本机调度。不会删原始文件或退出账号。断开前核对主机，避免误清本机引用。
