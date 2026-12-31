# Zoom 接入页设计与用户操作

[返回总览](../../CONNECTORS.md) · [连接指南](../../CONNECTORS.md) · 开发手册

## 设置页应如何呈现

用户可仅导入本地资料、仅授权 Zoom 账号或两者都用。应分别展示上次成功同步、数量、读取范围和错误。桌面端汇总最近成功时间，具体来源用 `jarvis-connect zoom status` 核对。零条记录只表示当前范围没有返回数据。

| 用户选择 | 用户要提供的信息 | MemoraX Work 处理 |
|---|---|---|
| 本地资料 | 自动查找 ~/Documents/Zoom，只有更换位置才需选目录 | 只读已导出文件，先显示数量再导入 |
| 日历线索 | 可选，需先同步 Apple 日历 default | 检索标题与地点，仅取疑似 Zoom 事件 |
| 应用活动 | 可选，先在「MemoraX Work 连接器」下同步应用使用记录 | 仅读取 `usage:default` 快照与最近 7 个自然日的重叠范围，遵守 Zoom 排除项 |
| 账号授权 | 在 Zoom 官网选择账号并核对权限 | 浏览器授权，令牌留在本机钥匙串。无需提交 Zoom 密码给 MemoraX Work |
| Team Chat | 核对授权页上的聊天权限，再选择是否同步，窗口 1–30 天 | 读取窗口内的可见会话和消息正文。不支持按单个联系人授权，组织可能禁止访问 |

## 用户授权与范围

- **本地导入**　打开连接器后核对文件数量，点「连接并同步」。如需换目录，点「设置连接 → 录制目录 → 修改目录」，选定后点「同步此目录」。同步成功后会记住选择。允许 MemoraX Work 读取所选目录及子目录中的字幕和会中聊天正文，以及录制文件名、大小和修改时间。请选专用目录。无需 Zoom 登录、麦克风、屏幕录制或为 Zoom 添加完全磁盘访问权限。关联日历和应用活动只使用上游快照，不新增系统授权。
- **云端排期**　在 Zoom 官网授予个人资料读取 `user:read:user` 和本人主持的会议列表读取 `meeting:read:list_meetings`。登录和续期使用本机钥匙串中的令牌。
- **云端聊天**　额外需要 `team_chat:read:list_user_sessions` 与 `team_chat:read:list_user_messages`。本机开发应用一次申请四项，`--chat` 仅控制本次是否读取正文。若不接受聊天授权，可只用本地导入，或由开发者另配仅有两项基础权限的应用。

首次绑定与范围配置在 connectors 目录执行以下命令。桌面端可对已配置的云端来源沿用原有天数及聊天选项刷新。

## 本地导入

```sh
uv sync --locked
.venv/bin/jarvis-connect zoom probe --local
.venv/bin/jarvis-connect zoom sync --local
.venv/bin/jarvis-connect zoom search --local --kind captions --keyword '项目'
.venv/bin/jarvis-connect zoom status
```

想关联上游信息时，在 probe 和 sync 中按需添加 `--calendar` 或 `--usage`。核对 `usage_snapshot` 中的上次成功时间及实际起止。若上游缺失、同步出错、范围已过期或已排除 Zoom，先核对应用使用设置并刷新，或去掉该选项。下次成功同步会整体替换本地快照，未选择的关联项也会移出。另选目录可用 `--folder "/path/to/Zoom" --profile archive`，后续命令沿用相同 profile。输出原文可能涉及个人资料，不要直接放入公共日志。

## Zoom 账号

已绑定的设备直接运行 probe 或 sync，无需每次重新登录。当前 MemoraX Work Personal Reader 仅限开发测试，正式发行方应预置公开客户端 ID。开发版由开发者在 Marketplace 配置 PKCE 和回调地址 `http://127.0.0.1:56329/zoom/callback`，用户不必提供客户端密钥。浏览器回到 127.0.0.1 后，以终端的 saved 和 probe 结果为准。若授权界面出现写入或管理员权限，取消并核对应用。

```sh
.venv/bin/jarvis-connect zoom login --client-id '<Public Client ID>'
.venv/bin/jarvis-connect zoom probe --days 7
.venv/bin/jarvis-connect zoom sync --days 7
.venv/bin/jarvis-connect zoom search --kind host_schedule
.venv/bin/jarvis-connect zoom get '<记录 ID>'
```

默认浏览器未出现授权页或使用了错误的浏览器配置时，在登录命令末尾加 `--manual`。在同一台 Mac 的目标浏览器打开输出的临时本机链接，8 分钟内完成授权，勿将链接发给其他人。保留共享访问权限复选框为未选中。回调页只代表收到响应，须以程序保存成功并验证通过为准。

启用聊天时在 probe 和 sync 添加 `--chat`。probe 处理本次指定范围但不写入快照。sync 成功会替换该来源和 profile 的旧快照。同步时必须重复传入所需开关。更换账号请用新的 --profile。

## 停用和清理

停止调用就不再采集。使用 `jarvis-connect zoom disconnect` 删除本机云端凭据，并在 Zoom Marketplace 管理已添加的应用中撤销访问。单独执行 `jarvis-connect zoom purge --confirm` 清理云端来源的本地快照，或加 --local 清理本地来源快照。不会影响原文件、账号或已有日历与应用记录。尚无自动后台任务。
