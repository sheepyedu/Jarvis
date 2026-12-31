# Just Press Record

## 用户操作

1. 在录音设备启用 iCloud Drive 存储。在 Mac 访达中确认「iCloud 云盘 → Just Press Record」里出现录音。手表文件可能稍后才到。可以右键选择「立即下载」。
2. 安装并登录支持原生音频的 Codex。确认本人账号有 Astra 6.3 权限并有权处理录音。MemoraX Work 不向你索取 Apple 密码或 Codex 令牌。
3. 在 MemoraX Work 的「连接器」打开 Just Press Record，检查自动找到的文件夹和文件数量。若范围不合适，点「修改目录」。默认包含目录及下一层日期目录内已有和新增的录音。
4. 打开「录音可查询全部记忆并新增、修改」，阅读授权范围，确认后点「连接并听取」。录音服务独立运行，无需等待首次 Dreaming。关闭完整记忆权限时，首次整理开始前可先「连接并等待」。
5. 查看已听取数量、逐字稿和记忆变更数量。关闭记忆开关可撤销完整读写权限。关闭「用于 MemoraX Work」可停止后续发送，已发出的请求无法撤回，原件、逐字稿和已保存的记忆保留。

6. 若提示跳过，点「定位异常文件」查看结构不完整的录音。请保留原件，等待下载完成或从录音设备重新导出。文件变更后下次同步会复查，也可点「立即同步」重新检查。

## 需要的权限

MemoraX Work 需要读取录音目录并写入自己的应用数据。经确认，已登录的 Codex 会将音频和衔接文字发送给 Astra 6.3，可能消耗额度。打开完整记忆权限后，模型可以按需获取私密和冷冻记忆片段。录音不会授予 Work 额外权限。无需麦克风权限。

## Agent 接入与验收

应用包内命令入口为 `~/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work`。先用 `--connector --cli just-press-record probe` 统计文件。绑定和发送前须确认用户选择，指定目录时给 probe 和 connect 传相同的 `--folder`。仅在明确许可后使用 `connect --confirm-audio`。检查 `sync` 退出码及 `status` 的 errors、waiting、incomplete、completed、files、lines、undated。last_partial 表示有录音被跳过，本次不会更新 last_ok。待下载、未稳定和失败项不能作为成功听取的证据。不要在日志中打印原文。

应用运行时按用户设置的间隔检查，默认 20 分钟，也可改为按需。根目录为 `~/Library/Application Support/Jarvis/just-press-record`。文件稳定两分钟后复制并校验 SHA-256。originals 存一份本地原件，events.sqlite3 记录路径、校验值、原始秒数、进度和语句，transcripts 存 Markdown。按日期目录和时间文件名确定本机时区的录音起点。改名时以媒体创建时间减时长估计，缺失时保留相对时间，不进入绝对时间线。暂停、跨时区及说话人标签均需抽查。

AVFoundation 仅转速及切片，Codex app-server 仅向 gpt-6.3-astra 以 medium 传 localAudio。第一段 10 分钟，后续安静或单人 15 分钟、双人 8 分钟、多人 4 分钟、未知 10 分钟，相邻重叠 60 秒，均指原始录音。模型返回播放秒数，乘 1.5 后叠加原片起点和录音起始时间。分段原子提交，跨段使用最近对话，未获确认的人物保留未知。无关背景不入库。单段格式错误最多试三次，失败后保留进度。检查 Codex 登录、权限和网络后重试，禁止改用其他模型或本地语音转写。仅将已完成且可定时的语句投影给记忆检索和 Dreaming。按录音发生时间核对迟到资料，不把同步时间当作谈话时间。


完整记忆权限通过应用内确认获得，旧版校音授权不会自动扩大范围。完整模式不依赖 Dreaming 启动。录音模型按需查询记忆，先暂存新增或修改，逐字稿落盘并核实引用后再由应用写入。遇到版本冲突会保留用户的最新编辑。输出中的 memory_created、memory_updated 和 memory_skipped 分别表示本次新增、修改、未采用。
