# MemoraX Work · Apple Watch

[1.03（72）安装、配对及使用流程](RELEASE-1.03.md)

MemoraX Work 是独立的 watchOS 应用。手表和 Mac 通过同一 iCloud 云盘容器（默认 `iCloud.com.jarvis.pulse`）交换文件，无需经过 iPhone 或移动端中继。录音文件和待办 JSON 使用 iCloud 云盘存储，未加上移动端 RPC 的应用层加密。请仅在合适的账号和设备上开启同步。

## 从手表开始

1. 首次打开时可查看三步引导或跳过。首页点波形开始，点方块停止。第一次录音需要允许麦克风访问，请先征得在场人员同意。
2. 录音时点「防误触」锁住停止按钮，长按解锁。手表会尝试保留近处人声并过滤静音和噪音。极短的声音可能不会生成片段。录音失败时请按提示检查麦克风权限或储存空间。
3. 向左滑到待办。点顶部范围可轮换「今天与逾期」「未完成」「最近完成」。点圆圈勾选，点标题查看详情。完成后可撤销，离线操作在重新连接后自动重试。点左上角的刷新按钮可手动同步。
4. 再向左滑到设置，查看最近录音、同步状态或调整人声过滤。点设置页左上角的问号可重看使用引导。首页底部的保存状态也能直接打开设置。
5. 表盘可添加录音与待办小组件。录音、停止、切换分别提供 App Intent，避免把开始误当成切换。可在快捷指令中选用。

## 在 Mac 上连接

- 使用同一 Apple 账号启用 iCloud 云盘。在 Mac 端「连接器 → MemoraX Work · Apple Watch 同步」中核对容器 ID，开启同步，点「立即同步待办」。在手表待办页点「刷新」。首次同步前，手表可在本地暂存录音。
- 在 Mac 上连接录音后，连接器可读取 `.m4a` 和时间线文件。手表显示「已上传」只表明 iCloud 文件上传状态，Mac 处理进度请在连接器中查看。
- 默认不导出私密待办。Mac 快照最多显示 80 条未完成和 10 条今日完成。表盘内容受系统隐私显示策略和 WidgetKit 刷新频率影响。
- 使用自定义容器时，先确保 Xcode 签名、App、Widget 与 Mac 容器标识一致。Mac 的自定义文件夹适合本地联调，只有双方都能访问同一文件时才能跨设备同步。

## 同步与录音

```text
Documents/
├── Recordings/YYYY-MM-DD/
│   ├── HH-mm-ss_<session>_<index>.m4a
│   └── HH-mm-ss_<session>_<index>.jarvis-audio.json
└── Todos/
    ├── snapshot-v1.json
    └── actions/<UUID>.json
```

手表把操作和缓存存入 Application Support。启动时优先展示上一次有效快照及未完成同步的本地修改。进入待办页、回到前台及收到 iCloud 更新时会刷新；若刷新尚未结束，新的通知会合并到下一轮。应用运行时每 30 秒补查。表盘独立读取云盘快照，时间线申请约 15 分钟后更新，实际时间由 WidgetKit 决定。每次新操作都有独立 UUID，重试复用 UUID。保留 ISO 8601 时间并增加可选 `actedAtMs` 区分同秒操作。Mac 在本地账本保存最近 10,000 个 UUID，快照回传最近 512 个确认。更早的已知操作重传时会重新进入确认尾部。Mac 对同一待办按有效时间和 UUID 决定先后，迟到的旧操作仅确认。多台设备的时钟偏差仍可能影响先后判定，建议开启自动校时。

音频流程使用 20 毫秒 DSP 帧和端侧 SoundAnalysis 分类。默认预录 2.5 秒、保留 6 秒短停顿、停顿 25 秒后分段，单段上限 10 分钟。满足人声门限后保存 16 kHz 单声道 AAC，旁边的 JSON 记录音频偏移与真实时间。过滤可能误收或漏收。

来电、音频路由变化或媒体服务重启时，应用尝试先封存当前片段并恢复。启动失败不会在后续路由变化时自行开始录音。冷启动时从 Staging 回收可读片段。待上传文件保存在 PendingUpload，连接后也会检查旧版本的本地镜像。上传前检查 MP4 容器并先准备同名时间线文件。实际后台录音和中断恢复受系统状态影响，需在真机验证。

## 安装与验证

真机需可签名且具有 iCloud Documents 能力的开发团队及匹配的容器。将 `watchOS/Signing.xcconfig.example` 复制为 `watchOS/Signing.local.xcconfig`，填写团队、包名及容器。执行 `python3 watchOS/Tools/project.py` 后用 Xcode 打开 `watchOS/JarvisWatch.xcodeproj`，确认两个目标的签名及容器，选择配对的手表运行。

从 MemoraX Work 仓库根目录运行以下命令。

```sh
# 本地核心、Mac 真实桥接、音频时间线、模拟器与设备 SDK 构建
bash watchOS/Tools/check-watch.sh

# 多客户端文件并发矩阵，回执由测试生成
bash watchOS/Tools/watch-matrix.sh

# 使用专用 Jarvis-Watch-Dev72 模拟器渲染合成页面
STOP_WATCH=1 bash watchOS/Tools/watch-screens.sh

# 小屏中英文控件验证，使用 Jarvis-Watch-Dev72-40mm
STOP_WATCH=1 WATCH_SIZE=40 MODES="idle guide guide2 guide3 capturing locked settings todos offline guide-en guide2-en guide3-en idle-en settings-en" bash watchOS/Tools/watch-screens.sh

# 增加 Mac 核心与 Watch 模拟器之间的本地文件交换
WATCH_SIM_INTEROP=1 bash watchOS/Tools/check-watch.sh
```

模拟器联调只在 Debug 模拟器上接受测试参数，使用隔离 Mac 数据及测试待办。脚本通过本地文件代替 iCloud 网络传输，验证真实 App 的读取、操作写入、Mac 的保存和手表的确认清理。系统 URL 唤起、Siri、麦克风与真实 iCloud 传播需另验。截图和逐项结果写入 `output/interop72/watch/`。
