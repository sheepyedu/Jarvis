# Jarvis E2E Sandbox

在独立的 `JarvisSandbox.app` 里测试真实 SwiftUI 界面。每个世界都有自己的桌面、记忆、偏好、Codex 配置和临时目录。默认使用合成数据和本机模拟服务。

Run the real SwiftUI app against synthetic profiles. Each world owns its desktop, memory, preferences, Codex home and temporary files. Simulated providers run on loopback by default.

## 一分钟上手 · Quick start

在仓库根目录执行以下命令。已构建的应用可以直接用 `open` 启动。首次编译和证书设置可能超过一分钟。

Run these commands from the repository root. A cached build starts directly with `open`. Allow extra time for the first compile and signing setup.

```sh
cd e2e-sandbox
./sandbox setup-cert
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
- `open` 缺少应用时会构建。默认世界名为 `default`，新世界默认使用 `daily-rich`。已有世界保留原预设和修改。多世界运行时给 `status` 或 `inject` 加 `--world NAME`。
- `open` builds a missing app. It defaults to world `default` and preset `daily-rich`, preserving existing data on reopen. When several worlds run, pass `--world NAME` to `status` or `inject`.

## 为什么无需反复授权 · Why prompts go away

沙盒把麦克风、通知、磁盘、辅助功能和日历权限作为可切换的测试状态，通知点击和语音输入也可模拟。重置世界无需更改 macOS 隐私设置。构建复用独立标识 `local.jarvis.sandbox` 和登录钥匙串里的 `Jarvis Sandbox Dev` 签名身份。首次创建证书可能需要用户信任，无法签名时脚本会警告并退回 ad-hoc 签名。

The sandbox virtualizes microphone, notification, disk, accessibility and calendar decisions. Clicks and voice fixtures can run without granting those OS permissions on every reset. A separate bundle ID and stable local signing identity keep sandbox builds distinct. The login keychain may require one-time trust for code signing. A warning and `-` indicate ad-hoc fallback. Real hardware access and optional native accessibility checks still follow macOS policy.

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
- 某些 macOS 版本会按应用标识缓存偏好。`open` 会从世界的 `home/Library/Preferences/local.jarvis.sandbox.plist` 传入访问范围、语音与引导设置，缺少通知历史时从空历史启动。直接启动旧版应用可能读到上一次运行的偏好。
- macOS may cache defaults by bundle ID. The launcher passes the world's access, voice and tour settings as startup overrides and shadows stale notification state when the plist has no history. Launching an older build directly can reuse cached preferences.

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

测试前先构建应用。可用编号或名称筛选场景，默认执行全部。报告写入 `reports/<timestamp>/`，含 HTML、Markdown、JSON 和场景证据。`--keep-world` 保留现场。`clean` 会删除已停止的临时 E2E 世界和自动命名的报告，`clean --all` 还会删除已停止的命名世界。需要保留的报告请指定其他输出目录。

Build before running GUI tests. Select a scenario by number or name, or run all. The runner writes HTML, Markdown, JSON and scenario evidence under `reports/<timestamp>/`. Use `--keep-world` to preserve the test profile. **Cleanup is destructive.** `./sandbox clean` removes stopped temporary E2E worlds and generated timestamped reports. `./sandbox clean --all` also deletes stopped named worlds. Use a separate `--report-dir` for durable evidence.

## 发布安全边界 · Release boundary

仅沙盒构建定义 `JARVIS_SANDBOX`。正式 Debug 和 Release 工程不得定义它。应用控制服务、虚拟权限与测试界面必须由编译条件隔离。发布前要对真实 Release 包执行分发检查。

Only the sandbox build defines `JARVIS_SANDBOX`. Production Debug and Release configurations must omit it. Sandbox-only code is compile-time gated. Run `./sandbox test 06` and check the result for skips. Without a Release bundle, static checks alone cannot verify the shipped binary. The distribution gate in `connectors/tools/check_distribution.py` must reject sandbox identifiers and control artifacts.
