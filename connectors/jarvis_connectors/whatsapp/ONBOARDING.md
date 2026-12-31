# WhatsApp · MemoraX Work 连接器

[统一接入、后台与迁移](../../docs/JARVIS.md) · [连接指南](../../CONNECTORS.md) · 开发与验收

## 用户操作与权限

1. 在 Mac 上安装 WhatsApp，用自己的手机在官方客户端关联设备，等所需会话出现在 Mac。设备关联只在 WhatsApp 中操作，MemoraX Work 不收集手机号、密码、二维码、验证码、备份密钥或 API 凭据。
2. 在内置的 **MemoraX Work 连接器** 下使用 WhatsApp，无需另行导入。先让MemoraX Work 主程序探测当前用户本机的 `ChatStorage.sqlite`。库存在且读取被拒时，在「系统设置 → 隐私与安全性 → 完全磁盘访问权限」核对并按需开启 `~/Applications/MemoraX Work.app`，再试一次。权限范围大于该库，可以拒绝并停用此项。无需授权通用 Python、终端、辅助功能或屏幕录制。
3. 按会话标识选定需要的私聊、本人备注或群聊。选择「全部」将覆盖未来新增的可见会话，可明确排除个别会话。隐藏、归档或已移除的会话不在可见范围。重新绑定会立即移除选区外的 MemoraX Work 消息缓存，应先确认。
4. 同步后核对最近成功时间、选中会话数及文本条数。是否加入统一后台刷新由用户另行决定。只有系统消息或媒体的会话可能没有文本。

只读本机已同步的普通文本、时间、收发方向及可用的群成员标识。不发送消息，不复制图片、音视频或备份。短时消息可能在消失前被缓存，敏感词过滤可能漏判。账号或本地库变化时应暂停并重新核对，避免混入其他账号的数据。

## 首次设置与核验

在 `connectors` 目录使用已安装的环境。首次按[统一接入说明](../../docs/JARVIS.md)确认主应用已安装。

```sh
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli jarvis whatsapp probe
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli jarvis whatsapp discover
```

用选定的 `chat_id` 替换示例 ID。多项可重复传 `--include`。明确全选时才改用 `--all`，可追加 `--exclude '会话ID'`。输出可能含私人会话名称，避免放入共享日志。

```sh
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli jarvis whatsapp bind --include '会话ID'
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli jarvis whatsapp sync
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli jarvis whatsapp status
```

若 `matches_binding` 为 false 或出现 `source_changed`，先检查当前客户端账号和历史缓存归属。换号时先确认要保留或清理的旧数据。不要自动覆盖已有绑定。最后一条命令只查本地状态。核对 `last_ok`、`last_attempt` 和 `error`，`scheduled` 表示是否纳入统一计划。用 `jarvis-connect jarvis status` 核对计划是否已加载。

## 停用、迁移与清理

- 撤回、删除、隐藏或归档导致本机记录不再合格时，下一次成功同步将移除对应缓存。暂停、失败或设备离线期间可能保留旧副本。缓存没有单独加密。
- 关闭「用于 MemoraX Work」只影响桌面使用。要停止采集，按[统一说明](../../docs/JARVIS.md)将 WhatsApp 移出后台选择。其他来源仍需共用授权时不要撤销整个助手的权限。
从旧版升级时，请按[单应用迁移指南](../../docs/JARVIS.md)验证和切换任务。
- 停止本项后台后，`jarvis-connect whatsapp disconnect` 解绑并保留可检索的历史，`jarvis-connect whatsapp purge --confirm` 另需用户明确确认，会清除此模块本地缓存。两者都不会删除 WhatsApp 源消息、退出账号或清除导出报告和派生记忆。
