# Jarvis E2E Sandbox

在独立的 `JarvisSandbox.app` 里测试真实 SwiftUI 界面。每个世界都有自己的桌面、记忆、偏好、Codex 配置和临时目录。默认使用合成数据和本机模拟服务。

Run the real SwiftUI app against synthetic profiles. Each world owns its desktop, memory, preferences, Codex home and temporary files. Simulated providers run on loopback by default.

## 一分钟上手 · Quick start

在仓库根目录执行以下命令。`open` 会自动检查并复用缓存。首次编译可能超过一分钟。

Run these commands from the repository root. A cached build starts directly with `open`. Allow extra time for the first compile.

```sh
cd e2e-sandbox
export JARVIS_SANDBOX_SIGNING=adhoc
./sandbox build
./sandbox open --world demo --preset daily-rich
```

在第二个终端进入同一目录，试一次权限拒绝，再恢复。启动终端按 **Ctrl+C**，或退出应用，启动器会停止本次模拟服务并保留世界。

In another terminal in the same directory, simulate denial and recovery. Press **Ctrl+C** in the first terminal or quit the app to stop its simulators and retain the world.

```sh
./sandbox status --world demo
./sandbox inject perms --disk false --mic true
./sandbox inject perms --disk true
./sandbox --json status
```

- CLI 使用 Python 3.9+ 标准库。应用构建需要兼容 macOS 26 的 Xcode、静态 zstd 和仓库的连接器构建环境。用 `./sandbox build --force` 强制重编译。
- The CLI uses the Python 3.9+ standard library. The app build needs Xcode with a macOS 26 SDK, static zstd and the repository's connector build environment. Use `./sandbox build --force` to recompile.
- `open` 和界面测试启动前都会检查源码、资源及签名，必要时重新构建。默认世界名为 `default`，新世界默认使用 `daily-rich`。已有世界保留原预设和修改。多世界运行时给 `status` 或 `inject` 加 `--world NAME`。
- `open` and GUI journeys validate the cached app before launch and rebuild it when needed. It defaults to world `default` and preset `daily-rich`, preserving existing data on reopen. When several worlds run, pass `--world NAME` to `status` or `inject`.

## 为什么无需反复授权 · Why prompts go away

沙盒把麦克风、通知、磁盘、辅助功能和日历权限作为可切换的测试状态，通知点击和语音输入也可模拟。重置世界无需更改 macOS 隐私设置。测试使用独立应用标识 `local.jarvis.sandbox`。上面的临时签名模式不会查询登录钥匙串。自动模式只会查找现成的签名身份，找不到时用临时签名。仅在确实需要稳定签名时，取消上述环境变量并手动运行 `./sandbox setup-cert`。它可创建并导入开发证书，信任设置由用户决定。

The sandbox virtualizes microphone, notification, disk, accessibility and calendar decisions. With `JARVIS_SANDBOX_SIGNING=adhoc`, builds skip the login keychain. Automatic mode looks for an existing signing identity and falls back to ad-hoc signing. For a stable identity, unset that variable and explicitly run `./sandbox setup-cert`. Only this command can create and import the certificate. Trust remains a manual decision. Real hardware and native accessibility checks still follow macOS policy.

## 结构与隔离 · Architecture and isolation

```text
sandbox ─┬─ worlds/builder.py ── template → world.json + home/ + tmp/
         ├─ simulators/control.py ── dashboard, providers, agents, remote nodes, voice
         └─ .build/JarvisSandbox.app ── SwiftUI, app control, connector filter
```

默认世界根目录为 `~/Library/Application Support/JarvisSandbox/worlds`，模板位于同级 `templates`。自定义 `JARVIS_SANDBOX_ROOT` 时，值直接指向世界根目录，模板放在其下的 `.templates`。在所有终端使用相同设置。

Worlds default to `~/Library/Application Support/JarvisSandbox/worlds`, with a sibling `templates` cache. An override points directly to the worlds directory and keeps its cache under `.templates`. Use the same setting in each terminal.

```sh
export JARVIS_SANDBOX_ROOT="$(mktemp -d)/worlds"
./sandbox world create lab --preset remote-cluster
./sandbox world clone lab experiment
./sandbox world list --json
./sandbox world reset experiment
./sandbox world delete experiment
```

- APFS 对固定模板使用 `clonefile`，复制已有世界使用 `cp -c -R -p`，不支持时回退到 `shutil.copytree`。复制保留修改，重置恢复预设。两者都会更新绝对路径、重建空的 `tmp/`，不会复制过滤器运行令牌。先停止世界再复制、重置或删除。
- APFS clones bounded templates with `clonefile` and existing profiles with `cp -c -R -p`. Ordinary copies are the fallback. A clone preserves edits and a reset restores the preset. Both rebind paths, start with an empty `tmp/` and omit runtime filter tokens. Stop a world before cloning, resetting or deleting it.
- 应用和模拟器分别将端口及令牌写到世界的 `tmp/app-control.json` 和 `tmp/sandboxd.json`。打开启动器打印的控制台地址，将后者的 `token` 粘贴到页面。令牌仅供本机使用，避免分享清单、日志或敏感截屏。
- The app and simulator write separate bearer credentials to `tmp/app-control.json` and `tmp/sandboxd.json`. Open the printed dashboard URL and paste the latter's `token` locally. Keep manifests, logs and sensitive captures private. See [CONTRACT.md](CONTRACT.md) for paths, environment variables and HTTP endpoints.
- 每个世界使用自己的偏好域，保存到 `home/Library/Preferences/local.jarvis.sandbox.plist`。克隆会去掉已知授权配置、Codex 登录与 SSH 目录。用户放进项目、聊天或文档里的内容仍会复制，分享前请另行检查。
- Each world mirrors a separate preferences domain to its own plist. Clones omit known credential files including Codex auth and SSH configuration. Review any custom projects, conversations and documents before sharing a clone.

## 五套预设 · Presets

| 名称 / Name | 用途 | Use |
| --- | --- | --- |
| `fresh` | 空桌面、记忆与连接器，首次授权和首次整理待启动 | First launch, onboarding and first Dreaming pass |
| `daily-rich` | 双语聊天、待办、日报与周报，15 条记忆含私密与冻结各一条 | Three chats, active and completed tasks, daily and weekly reviews, 14 active memories plus one frozen |
| `remote-cluster` | GPU Server、Dev Server、Offline Lab，跨机协作组、带中文和空格的媒体路径 | Two live simulator nodes, an offline profile, linked Work history and PNG/WAV/MP4 attachments |
| `privacy-filter` | 飞书、企微、本地和远端 Codex、Gmail、Notion 各有一对待过滤样本 | Six fail-closed sources. Each pending batch includes one ordinary and one sensitive record |
| `edge-faults` | 周日月末、深夜提醒、后台聊天、截断文件、额度恢复 | Sunday month end, outstanding reminders, delayed chat, damaged fixtures and a quota retry |

四套非空世界均包含飞书、企微、微信导出、Gmail、Notion、GitHub、日历、Just Press Record、本地和远端 Codex 快照。笔记和偏好按 Swift 定义保存为 `knowledge` 的状态 0 和 3。微信仅有合成导出，没有安装或授权外部读取器。

All populated presets include these ten synthetic sources. Notes and preferences use the native `knowledge` states 0 and 3. The WeChat fixture is an offline export with no external reader grant. Native stores read `remote/hosts-v1.json` and `filter/config-v1.json` under the world's Jarvis support directory. The initial mirrors are `remote-hosts.json` and `filter-config.json`.

## 实时注入 · Live injection

```sh
./sandbox inject message --source feishu --sender Alice --text "明天确认时间"
./sandbox inject message --source gmail --sender Alice --text "PRIVATE_DEMO" --sensitive
./sandbox inject perms --notifications true --calendar false --accessibility true
./sandbox inject clock --iso 2026-05-31T21:55:00+08:00
./sandbox inject clock --advance 3600
./sandbox inject clock --reset
./sandbox inject chaos --node gpu-1 --action offline
./sandbox inject chaos --node gpu-1 --action latency --latency-ms 800
./sandbox inject chaos --node gpu-1 --action online
./sandbox inject filter --mode drop_sensitive
./sandbox inject voice --scenario mid_pause --text "明天的日程"
./sandbox inject notify-click --id "$NOTICE_ID"
```

- `message` 写入模拟数据源，实际入库仍由连接器同步决定。`privacy-filter` 中运行 `./sandbox inject filter --mode drop_sensitive --pending` 可把六批样本交给 Swift 服务，正常返回的保留掩码为 `10`。打开 `./sandbox inject --help` 查看事件，子命令加 `--help` 查看可选值。
- `message` adds provider data. Connector sync controls publication. In `privacy-filter`, add `--pending` to replay all six batches through the Swift gateway. Expect `10` for each under `drop_sensitive`. Use `inject KIND --help` for modes. Voice events use simulated transcripts with 16/24 kHz clips.
- `edge-faults` 从北京时间 2026-05-31 21:55 开始。23:30 和次日 01:45 的未读提醒可在 08:30 补发。执行 `./sandbox test 03` 验证补发与点击，或从应用 `GET /v1/sandbox/notifications` 的 `delivered` 取出 `NOTICE_ID`。损坏样本以 `.part` 存在 `connectors/faults/`，不会破坏启动时的有效数据库。
- `edge-faults` starts at Sunday month end in UTC+8. Scenario 03 advances through quiet hours and clicks a morning reminder. To replay an in-flight turn separately, use `./sandbox inject background-chat` in a simulated edge world. It starts a delayed request and navigates away. Pending chat state lives in the running app.

## 混合模式与回归 · Hybrid mode and regression tests

```sh
./sandbox open --world hybrid --preset daily-rich --real-agent
./sandbox open --world quiet --preset fresh --headless --no-sim
./sandbox test 03 --keep-world
./sandbox test all --report-dir "$PWD/my-test-run" --json
./sandbox test 06
```

混合模式保留模拟服务，但本机应用可调用已安装的真实模型客户端。请在专用世界内单独准备测试登录。启动器不复制个人凭据。非空世界默认 `homeAccess=full`，真实模型可能联网、读取文件并产生费用。配置目录隔离不能限制任意命令的系统权限。

Hybrid mode keeps the simulators and lets the app use real installed agents. Prepare separate test credentials inside that world. The launcher supplies isolated `HOME`, `CFFIXED_USER_HOME`, `CODEX_HOME` and `TMPDIR`. Full-access agents can read files, run commands, use the network and incur charges. Profile isolation is not an OS security boundary. `--headless` avoids stealing focus. `--no-sim` skips the daemon and dashboard, retaining standalone shims unless `--real-agent` is set.

沙盒禁用额外来源的真实同步、OAuth 和企业微信扫码授权。请使用模拟器注入样本。场景 08 根据应用内语音桥实际发送的事件选择测试输入，报告中的 `local_transcript_protocol` 标明协议。纯文本版本验证口头打断与恢复，带播放标识的版本额外验证过期转录。两者均检查迟到音频和播放完成事件。无法识别协议时测试失败。

Live additional-source sync, OAuth and WeCom sign-in are disabled in the sandbox. Inject fixtures through the simulator. Scenario 08 reports the bundled voice bridge's `local_transcript_protocol`. Text-only bridges exercise spoken interruption and recovery. Tagged bridges also exercise stale transcripts. Both test late audio and playback completion. Unknown protocols fail the check.

### 自动化验收 · Verification

```sh
python3 -B -m unittest discover -s tests -v
python3 -B ../macOS/Tools/check-voice-turns.py
./sandbox test 01 02 03 --strict
./sandbox test all --strict --repeat 2 --release-app /path/to/Jarvis.app --report-dir "$PWD/review"
python3 -B e2e/verify_report.py "$PWD/review" --full --repeat 2
./sandbox test 06 --strict --release-app /path/to/Jarvis.zip
```

| 编号 | 验证内容 | Evidence |
|---|---|---|
| 01 | 首次打开、虚拟权限、导航、设置弹窗与 HUD | Window, attached sheet, PID-specific AX check |
| 02 | 六个合成来源、敏感标记、关键词、断线拒绝、重新投递 | Provider fixtures → production Store.sync → Swift gateway → SQLite |
| 03 | 跨夜整理、额度故障恢复、免打扰与晨间通知 | Swift Dreaming, scripted MCP client, saved history and navigation |
| 04 | 回声、敲击、停顿、打断、转向与并行聊天 | WAV samples, injected transcripts and agent receipts |
| 05 | 双节点、断线恢复、文件与多智能体隔离 | Local daemons, PTY, media and collaboration |
| 06 | 发布工程、签名、资源与测试接口隔离 | Production source and actual .app or .zip |
| 07 | 取消、重复发送、中文与表情、保存与重启 | Real chat store, rotated control credential |
| 08 | 静音、过期音频、手动播放、权限收回 | Local and Codex voice controllers |
| 09 | 非法控制请求、权限与两个世界并行 | Invalid inputs, wrong credentials and concurrent isolation |
| 10 | 额度耗尽、重启、退避和定时接续 | Injected quota error, persisted deadline and native scheduled tick |

自动化中的非周报场景把合成的上周周报标为已读，避免通知挡住待检控件。03 依旧验证周报和通知。手动世界不受影响。

Non-report journeys pre-mark the previous synthetic week as read to keep the controls visible. Scenario 03 still exercises reports and notices. Manual profiles remain unchanged.

可按编号、场景名或预设筛选。每次重复都会新建测试世界。证据目录必须为空，默认保存在 `reports/<timestamp>/`，含 HTML、Markdown、JSON 和截图。检查 `completed`、`summary` 与具体断言。每个场景结束时复核 Swift 和测试代码摘要，检测到并行改动就会标记未完成并返回失败。部分跳过显示为 `partial`，全跳过或没有有效断言均失败。`--strict` 遇到任何跳过均返回非零退出码。AX 检查只使用已有权限。指定的发布包缺失直接失败。

`verify_report.py` 只读复核严格模式的结果。它会检查重复次数、断言、场景和截图的完整性，检测截图缺失、损坏或摘要变化。它不能证明报告本身未被伪造。

The offline verifier cross-checks scenario IDs, iterations, assertion results and screenshot hashes. It detects missing or damaged evidence and does not authenticate the report itself.

Select journeys by number, name or preset. Every repetition starts fresh. Use an empty output directory. Reports contain HTML, Markdown, JSON and native captures. Check `completed` and individual assertions. A Swift or harness source change detected between journeys invalidates the run. A skipped check yields a partial result. An empty or skip-only scenario fails. Strict mode also fails partial results. An explicit missing release always fails.

模拟模式使用本机测试服务。语音场景使用合成波形和转录事件，真实音频门控另跑离线组件测试。远程节点在本机，模型采用脚本。此套测试不能证明真实蓝牙、识别准确率、在线服务、外部 SSH 或系统授权弹框正常。

Simulated runs combine native application paths with scripted models, virtual permissions, synthetic media and local remote nodes. Run hardware, recognition, live providers, external SSH and OS authorization checks separately.

`--keep-world` 保留现场。`clean` 只删除带临时标记且已停止的世界，以及匹配路径、标记为临时并已完成的自动报告。手动目录和未完成报告保留。旧世界可通过 `world delete NAME` 单独清理。`clean --all` 也会删除已停止的命名世界。

Use `--keep-world` for debugging. Cleanup removes stopped temporary profiles and completed temporary reports whose saved paths match. Custom and incomplete reports are preserved. Use `world delete NAME` for a legacy profile. **`clean --all` also removes stopped named worlds.**

## 发布安全边界 · Release boundary

仅沙盒构建定义 `JARVIS_SANDBOX`。正式 Debug 和 Release 工程不得定义它。应用控制服务、虚拟权限与测试界面必须由编译条件隔离。发布前要对真实 Release 包执行分发检查。

Only the sandbox build defines `JARVIS_SANDBOX`. Production Debug and Release configurations must omit it. Sandbox-only code is compile-time gated. Run `./sandbox test 06` and check the result for skips. Without a Release bundle, static checks alone cannot verify the shipped binary. The distribution gate in `connectors/tools/check_distribution.py` must reject sandbox identifiers and control artifacts.
