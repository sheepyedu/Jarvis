# MemoraX Work（Apple Watch）

## 用户操作

1. 在 Apple Watch 安装并打开 **MemoraX Work**，确认手表与 Mac 使用同一 Apple 账号并开启 iCloud 云盘同步。
2. 轻点手表中央按钮开始抗打断人声监听。MemoraX Work 在端侧实时分辨环境噪声、商场喧哗、背景媒体与人类交流声音，只保留完整交流片段并自动丢弃噪音，按日期与时间命名写入 `iCloud 云盘 → MemoraX Work → Recordings`。
3. 在 Mac 版 MemoraX Work 打开「连接器 → MemoraX Work · Apple Watch 同步」，核对自动发现的 iCloud 目录、人声片段数量与手表双向待办同步状态。
4. 确认 Codex 已登录且具备 Astra 6.3 音频权限，选择是否开启完整记忆读写权限后点击「连接并听取」。
5. 同步完成后，点击「逐字稿」核对按真实交流时间线还原的对话记录，并可查看端侧过滤节省的音频处理比例。

## 需要的权限

MemoraX Work 仅读取 MemoraX Work 的 iCloud Drive 共享容器目录（`Recordings` 与 `Todos`），并在本机保留归档与逐字稿。音频经由已登录的 Codex 发送至 Astra 6.3，可能消耗额度。手表待办双向同步默认不包含私密待办，可在设置中按需调整。

## Agent 接入与验收

应用包内命令入口为 `~/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work`。先执行 `--connector --cli jarvis-pulse probe` 统计 iCloud 目录内人声片段数，获得用户明确许可后再执行 `connect --confirm-audio` 与 `sync`，并通过 `status` 核对 `files`、`completed`、`lines`、`watch_clips`、`watch_monitored_sec`、`watch_kept_sec` 与 `errors`。
