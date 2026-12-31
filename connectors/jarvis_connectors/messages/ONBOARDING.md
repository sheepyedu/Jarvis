# Apple 信息 · MemoraX Work 连接器

[统一接入、后台与迁移](../../docs/JARVIS.md) · [连接指南](../../CONNECTORS.md) · 开发手册

## 用户操作与权限

1. 打开 Mac 的「信息」，确认要同步的 iMessage、短信或 RCS 已经出现在这台 Mac。若只有 iMessage，先核对 [Apple 的设备同步设置](https://support.apple.com/en-ca/guide/icloud/mm0de0d4528d/1.0/icloud/1.0)。MemoraX Work 无法补齐尚未同步到 Mac 的记录。
2. 在内置的 **MemoraX Work 连接器** 下使用「信息」，无需另行导入。实际需要的是只读访问当前用户的 `~/Library/Messages/chat.db`。用MemoraX Work 主程序探测。库存在且访问被拒时，在「系统设置 → 隐私与安全性 → 完全磁盘访问权限」中核对并按需开启 `~/Applications/MemoraX Work.app`，再试一次。此权限远大于单个会话的范围。可以拒绝并停用本项。缺少源库或格式不兼容时，增加权限不能解决问题。
3. 查看会话列表，用会话 ID 选择需要的聊天。脱敏号码或同名群聊容易混淆，先确认身份。只有明确选择全部时才包含未来新增会话。调整范围前要确认，重新绑定会立即移除选区外的 MemoraX Work 消息缓存。
4. 首次同步后核对最近成功时间、消息类型和可检索条数。可选的后台同步在MemoraX Work 主程序中单独选择。无需 Apple 账号密码、验证码、通讯录、辅助功能或屏幕录制权限。

读取器只保存选定会话中过滤后的文字、部分卡片标题、时间和收发方向等信息。不复制附件，不发送消息或标为已读。验证码过滤可能误判或漏判，缓存没有单独加密。会话列表和查询结果也可能含隐私信息。

## 首次设置与核验

在 `connectors` 目录使用已安装的环境。首次按[统一接入说明](../../docs/JARVIS.md)确认主应用已安装。先检查权限和会话范围，再由用户决定绑定哪些会话。

```sh
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli jarvis messages probe
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli jarvis messages discover
```

将示例 ID 替换成用户刚选定的 `chat_id`。多项可重复传 `--include`。确实需要全选时才将 `--include '会话ID'` 换为 `--all`，可追加 `--exclude '会话ID'`。

```sh
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli jarvis messages bind --include '会话ID'
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli jarvis messages sync
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli jarvis messages status
```

`bound` 只说明选过范围。核对 `last_ok`、`last_attempt` 和 `error`。空会话、敏感过滤和库未授权要分开判断。以上最后一条只查本机缓存状态，`scheduled` 表示是否纳入统一计划。用 `jarvis-connect jarvis status` 核对计划是否已加载。

## 停用、迁移与清理

- 关闭「用于 MemoraX Work」只影响桌面使用。要停止采集，按[统一说明](../../docs/JARVIS.md)将「信息」移出后台选择。其他来源仍需共用授权时不要撤销整个助手的权限。
从旧版升级时，请按[单应用迁移指南](../../docs/JARVIS.md)验证和切换任务。
- 停止本项后台后，`jarvis-connect messages disconnect` 解绑并保留历史，`jarvis-connect messages purge --confirm` 另需用户明确确认，会清除此模块的本地缓存。两者都不删除系统「信息」中的原件，也不会移除已导出文件或派生记忆。
