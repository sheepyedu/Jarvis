# MemoraX Work · Apple Watch 同步

MemoraX Work 是运行在 Apple Watch 上的独立抗打断人声录音与待办伴侣。手表端实时分辨环境噪声与人类交流声音，自动丢弃纯噪音，只把完整的人声交流片段按时间命名同步至 iCloud Drive，由 Mac 版 MemoraX Work 经 Astra 6.3 还原精确时间线逐字稿并双向同步待办。

## 用户操作

1. 在Apple Watch 的 MemoraX Work 里，确认手表与 Mac 登录同一 Apple 账号并开启 iCloud 云盘同步，打开 MemoraX Work 并允许麦克风权限。

2. 在「系统设置」里，点 Apple 账号 → iCloud → 云盘，开启「同步此 Mac」，确保 Mac 能读取 MemoraX Work 的共享 iCloud 容器。

3. 在「访达」里，打开「iCloud 云盘 → MemoraX Work → Recordings」，确认手表完成交流后已自动生成按日期和时间命名的人声片段。

4. 在 MemoraX Work 里，按下方说明检查 Codex 账号，再打开「连接器 → MemoraX Work · Apple Watch 同步」。核对自动发现的 iCloud 目录、人声片段数量与待办双向同步状态。

![核对 MemoraX Work 的 iCloud 目录与待办状态](../../GuideImages/jarvis-pulse/recordings.png)

5. 在 MemoraX Work 里，核对默认目录无误后点「连接录音」，或在弹窗中选择「连接并听取」；也可点「立即同步待办」立即向手表推送最新非私密待办。

6. 在 MemoraX Work 里，点「逐字稿」核对按真实交流时间线还原的对话记录，点「原始录音」可抽查已过滤后的交流音频。

## 需要的权限

1. 在 MemoraX Work 里，点「设置 → 智能体接入」，确认已登录具备 Astra 6.3 原生音频权限的 Codex 账号。

2. 在 macOS 的文件访问弹窗里，核对 MemoraX Work 申请的 MemoraX Work iCloud 目录并点「允许」。音频发送与记忆读写会分别确认。

3. 在 MemoraX Work 里，请确认有权处理这些录音。手表待办双向同步默认排除私密待办，可在「连接器 → MemoraX Work · Apple Watch 同步」或「设置 → 通用」中按需开关。

## 读取范围

仅读取 MemoraX Work 的 iCloud Drive 共享容器（Recordings 人声交流片段与 Todos 待办快照）。端侧已剔除环境静音与噪音，显著减少音频处理量。关闭「用于 MemoraX Work」会停止继续发送新片段，已保存的本地原件、逐字稿与记忆会保留。

## 确认结果

在连接器卡片查看已听取片段数、端侧噪音过滤节省比例以及待办同步状态；若手表刚录完还在上传，稍后点击「立即同步」即可。

在 MemoraX Work 里，默认每 20 分钟同步一次。点卡片上的间隔可调整时间。想自己决定何时更新，可以改选「按需同步」。已有设置会保留。
