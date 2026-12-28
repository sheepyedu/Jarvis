# Windows 手机连接

设置中的「连接 iPhone」默认关闭。打开后选择「配对新设备」，在 iPhone 的 Jarvis 中扫描二维码，或复制一次性链接。链接只在十分钟内有效，刷新、取消、首次成功配对或关闭功能会让旧链接失效。请仅交给要配对的设备。已配对设备在重新打开后使用自己的凭据重连。

## 连接与授权

- 局域网默认选择一块私有 IPv4 网卡，监听 TCP 47910。Wi-Fi 与虚拟网卡并存时，可在网络设置中指定地址。在 Windows 防火墙里只对可信网络放行。程序不代替用户修改防火墙。
- 可配置兼容项目 relay 的 HTTPS 或 WSS 中继和可选令牌。回环地址可以用 HTTP 或 WS。开发版 iPhone 应用用 APNs 沙盒，正式应用可在网络设置中关闭沙盒选项。APNs 证书由中继服务端配置。本地 QA 仅监听 127.0.0.1 随机端口，拒绝远程中继。
- 凭据、签名密钥和设备配对记录由主进程保护。主机使用与 iOS JarvisMobileCore 一致的配对、签名重连、双向加密帧和推送载荷。中继只接收路由信息和密文。设备撤销后关闭现有连接并阻止旧身份重连。
- 新设备的 Work 权限上限为只读。工作区写入、完全访问需在电脑上为这台设备授权。聊天、任务和工作会话按现有协议同步。私密记忆和关联隐藏待办不进入普通快照。手机发送聊天使用隔离的 Codex 通道，不继承原对话的完全访问权限。Windows 不提供旧版私密记忆解锁。
- 断线重试使用设备标识和 op_id 去重。电脑和手机修改同一字段时返回冲突，修改不同字段按版本合并。离线超过五分钟的工作发起或消息发送需要再次确认。若上次操作的结果无法确认，保留待核对状态以避免自动重复执行。
- 语音使用 16 或 24 kHz 单声道 PCM16。新一轮打断销毁旧音频生产者，丢弃过期 PCM、旧轮转写和重复序号。真实语音依赖对应的本机语音引擎和账户授权。

### 多台手机与换网

两台手机的名称可以相同。调整 Work 权限或撤销配对时，核对确认框中的设备 ID 和配对时间。设备列表默认显示 ID 前八位，如果前缀重复，会显示完整 ID。每台设备独立保存权限和操作回执。

同一台手机换网时可暂时同时保留局域网和中继连接。同一路径重新认证成功后，电脑才会替换该路径上的旧连接。重复的中继握手和迟到的旧会话消息不会挤掉已认证的新会话。测试推送等待中继回执时，其他设备可以继续同步。请求已经发送但结果不明时，原操作编号不会再次投递。

手机重新连接时，电脑会复查日报、周报和 Dreaming 摘要的可见性。旧增量中若含已撤回的文字，电脑会要求手机重新获取当前快照。此机制只保护后续同步，无法收回断网前已在手机显示或另存的内容。

远程 Work 会话通过 `host_id` 区分同名服务器。标识与本机保存的 SSH 账号、端口、身份文件路径和目录绑定。上述配置改变后，旧标识失效。旧客户端用主机名启动任务时，电脑只接受唯一匹配。该能力由协议提供，手机端是否显示远程启动入口取决于 iOS 客户端版本。Work 问题只能在原会话、原回合回答。包含秘密字段的表单需要在电脑上填写。

## 复核方法

在 windows 目录运行以下命令。Windows 测试需将 JARVIS_TEST_ROOT、TEMP、TMP 设为专用测试目录。

```powershell
node --test tests/phone.test.cjs tests/phone-isolation.test.cjs tests/phone-network.test.cjs
```

脚本通过真实的本机回环 WebSocket 和模拟中继检查首次配对、重新连接、撤销、通知密文、同步冲突、重复提交、Work 和音频打断。终端应答器不访问真实账号。语音用例使用合成数据。

`phone-isolation.test.cjs` 使用两台同名模拟手机和本机回环 HTTP 测试推送阻塞。来源撤回用例将虚构记录送入实际连接器和生活数据模块，将公开记录改为私密后再从旧游标拉取。另有列表翻页、远程账户选择、过期审批和分步回答检查。远程启动在派发之前截获，不建立 SSH 连接。`phone-network.test.cjs` 的换网与中继乱序用例由模拟网卡及套接字事件驱动。

在有 Swift 工具链的 Mac 上，另运行以下命令。

```sh
node --test tests/phone-swift.test.cjs
```

这项测试直接编译项目中的 iOS JarvisMobileCore 源码，使用客户端的 PairingURI、ClientHello、E2EESessionCipher 和 SyncSnapshot 对接 Windows 端实现。它检查配对、握手签名、收发密文、快照解析和持久身份重连。尚需分别在实体 iPhone、真实跨网中继和实际 APNs 配置中验收。

在已登录的 Windows 桌面用户下，可用 `node tests/ui-run.cjs phone1 phone` 检查打包版。请将 Playwright Core 和 jsQR 安装在测试工具目录，使用独立的 QA 用户目录。脚本直接从测试窗口读取临时配对二维码，检查重新配对、权限、撤销和停止服务。不要在没有交互式登录的系统服务会话中验证设备凭据存储。

## 用 iOS 的 Swift 核心进行业务互通复测

在有 Swift 6 和 macOS 15 SDK 的 Mac 上，从项目的 windows 目录执行。

```sh
node --test tests/phone-business.test.cjs tests/phone-swift.test.cjs
```

新增的业务测试将未改动的 iOS JarvisMobileCore 源文件与 `tests/phone-business.swift` 一起编译。Swift 的 `RelayTransportClient` 直接通过 `URLSessionWebSocketTask` 连接 Windows 服务模块的本机临时端口，亲自完成配对、签名重连、消息收发、序列化和解码。Node 只准备样本、启动进程并核验每个场景结果。原来的 `phone-swift.test.cjs` 仍保留，单独验证握手和快照。

| 场景 | 核验结果的含义 |
| --- | --- |
| transport | 新会话完成加密心跳，断开后使用原设备凭据重新连接，获得新的会话 ID。 |
| snapshot、outbox | 公开快照跨多页拼接，排除私密、冻结记忆及隐藏待办。Swift 预览缓存可加密保存和读取，不缓存记忆正文。离线创建并继续修改待办，重新加载队列后由临时 ID 映射至正式 ID。重复操作只返回首次回执。 |
| conflict、proposal | 同一字段的两次编辑出现真实版本冲突，选择保留手机内容后，另一字段的更新仍保留。采用完成建议时使用当前签名。 |
| memory | 人物类别、家庭分组、结构化字段、置顶、冻结、解冻以及拒绝读取私密记忆。 |
| chat | 延迟超过五分钟的高风险消息先等待确认，确认后送达。新聊天使用正式 ID，能读到回答、上一页和实时完成事件。 |
| work、workMetadata、workAccess | 只读手机不能发起完全访问任务。打开等待提问的 Work 详情、回答问题，并用 Swift 的 hydrate / after / older 合并逻辑确认最终答复只出现一次，开始时间和序号可用。 |
| review | 实际解码整理状态、已完成待办及 24 个小时分桶。 |
| voice16000、voice24000 | 使用 iOS 原生语音状态机，以客户端临时会话 ID 发起会话。合成 PCM 经 Windows 手机语音桥和内存回声器返回，按采样率各核对两轮实际字节、打断及回执 ID 复用。 |

只要使用全新测试目录即可重复执行。Windows 上运行 `node --test tests/phone-business.test.cjs` 会运行 3 个纯 Node 的回归检查，涵盖预览隐私标记、Work 回答序号和手机语音临时会话。跨系统复测需要另外运行下面的双进程流程。

### 隔离的 Mac 客户端与 Windows 主机

Windows 端使用 Windows 测试包中的 desktop 模块、tests/phone-core.cjs、tests/phone-support.cjs、模拟智能体及项目依赖。将 JARVIS_TEST_ROOT、TEMP 和 TMP 指向专用临时测试目录。Mac 端保留完整的项目源码和本地 Swift 编译环境。客户端与服务端都不需要读取真实身份或模型账户。

1. 由控制脚本使用私有标准输入和标准输出管道，在 Windows 的 windows 目录启动 `node tests/phone-core.cjs serve`。不要分配交互式终端。读第一行 JSON 的 `port` 字段。服务仅绑定 Windows 的 127.0.0.1 随机端口。
2. 使用已授权的通道，将 Mac 的 127.0.0.1 本地端口转发至上述 Windows 回环端口。转发只传递 TCP 字节，不解析业务帧。不要把监听地址改成公网地址。
3. 向 Windows 进程的标准输入写入一行 `pair` 并刷新，读下一行一次性配对 URI。将这一行原样传给 Mac 的 `node tests/phone-core.cjs client <本机转发端口>` 子进程的标准输入，然后结束客户端输入。配对 URI 只经过进程管道，不打印、不落盘、不放入命令行参数或环境变量。脚本仅替换本次测试 URI 的回环端口，保留主机身份和原始配对凭据。
4. 客户端应输出上述 13 个场景各一行 `pass`，并以 0 退出。无论测试成功或失败，都向 Windows 进程写入一行 `stop`，关闭输入，等待进程退出，再关闭端口转发。服务端输入闲置时的保护时限为 240 秒。
5. 若有失败，重新建立新测试主机并使用新邀请。不要把一次性链接或私有环境变量写入报告。客户端只打印预定义的场景和错误类别。

这套测试使用真实客户端核心、真实 WebSocket、临时 SQLite 数据和 Windows 手机模块。模型回答来自隔离应答器，语音来自合成数据。测试不证明 iPhone 真机界面、摄像头扫码、实体音频采集、真实 APNs、跨公网中继和实际云模型可用。

### 通过进程管道执行跨平台验收

`tests/phone-cross.cjs` 提供一条不依赖端口转发的验收路径。Mac 上的 Swift 客户端连接 Mac 本机的临时 WebSocket，Windows 驱动也只连接本机隔离的测试服务。两端使用私有标准输入和标准输出传递完整的 Jarvis 消息。中间驱动只检查消息类型、大小和连接编号，不解密业务正文。它验证两端的协议兼容性，网络路径与实体手机直连不同。

#### 先在一台 Mac 上自检

从 windows 目录执行以下命令。需要 Node 24 或更高版本、项目已有依赖和 Swift 6 工具链。

```sh
node tests/phone-cross.cjs demo
```

演示会在独立子进程启动同一份 Node 主机模块，生成临时配对身份和业务样本，运行上面列出的 13 项 Swift 检查，并确认主机测试目录已清理。Mac 双进程自检通过只能证明本机消息驱动与协议可用。Windows 端运行环境还需下面的跨机验收。

成功时首行是仅含 `connections`、`tx`、`rx`、`ms`、`exit` 的 JSON 汇总。之后每个场景各输出一行，例如 `transport pass` 和 `voice24000 pass`。要求全部 13 项为 `pass` 且驱动退出码为 0。连接次数至少为 3，覆盖首次配对、凭据重连和离线队列重连。收发计数是 WebSocket 消息条数，可能随事件调度略有变化。耗时从启动 Swift 验证算到主机退出，不含编译。汇总中的 `exit` 只表示主机进程退出码。

#### 接入已授权的 Windows 测试进程

1. 在 Windows 测试目录准备相同版本的 `tests/phone-cross.cjs`、`tests/phone-core.cjs`、`tests/phone-support.cjs`、desktop 模块、内置测试应答器和 Node 依赖。为本次任务设置独立且已存在的 JARVIS_TEST_ROOT、TEMP 和 TMP。
2. 使用测试环境已有的进程启动器，以 windows 目录为工作目录，执行 `node tests/phone-cross.cjs host`。省略 `host` 也兼容。主机必须以非交互模式启动，标准输入和标准输出接到私有双向管道，不分配终端，不将输出重定向到普通文件。
3. 启动器向 Mac 提供标准的 Node 子进程接口。标准输出只传协议行，不能插入提示、启动横幅或诊断文本，不能把标准错误合并进去。须保证传输保密、完整且有序。主机第一行包含敏感的一次性邀请，禁止记录管道内容、打开命令回显、保存中间文件或通过参数传递邀请。
4. 在 Mac 上从 windows 目录调用 `run(spawnHost)`。下面的示例约定 JARVIS_QA_HOST_LAUNCHER 指向团队已配置的可执行启动器。该变量是示例注入点，脚本本身不选择远端机器、不管理凭据。启动器需完成第 2 步并将子进程退出状态传回。

```sh
node <<'JS'
const { spawn } = require('node:child_process')
const { run } = require('./tests/phone-cross.cjs')
function spawnHost() {
  const launcher = process.env.JARVIS_QA_HOST_LAUNCHER
  if (!launcher) throw Error('Missing QA launcher')
  return spawn(launcher, [], {
    shell: false,
    stdio: ['pipe', 'pipe', 'pipe'],
    windowsHide: true,
  })
}
run(spawnHost).then(
  ({ passed }) => { if (!passed) process.exitCode = 1 },
  () => {
    console.error('Mobile QA did not complete')
    process.exitCode = 1
  },
)
JS
```

#### 管道约定与失败核对

`spawnHost` 同步返回此轮专属的 ChildProcess。驱动会消费其标准输出、排空标准错误，必要时在超时后终止该子进程。常规接入无需自行解析下面的协议，也无需调用 `phone-core.cjs serve` 的 `pair` / `stop` 交互。

| 方向 | 消息 | 说明 |
| --- | --- | --- |
| 主机到驱动 | 首行仅有 `uri` | 仅在私有管道中传递。驱动为本轮替换 Mac 本机的回环端口。 |
| 驱动到主机 | `connect`、`write`、`disconnect` | 每条消息携带连接编号 `i`。写入时，`data` 是一整条 WebSocket 文本消息。 |
| 主机到驱动 | `receive`、`closed` | 只投递到编号对应的连接，已关闭连接的迟到消息不会转给新连接。 |
| 驱动到主机 | `end` | 本轮结束。关闭套接字、释放服务与临时数据，等待进程退出。 |

消息采用 UTF-8，每行一个 JSON 对象，接受 LF 和 CRLF。单条 WebSocket 消息最多 512 KiB。主机首行等待上限为 30 秒，Mac 回环监听启动上限为 8 秒，主机退出等待上限为 20 秒。主机进程另有 180 秒的总保护时限。

如果启动失败，先核对测试根目录、Node 依赖、进程管道和 Swift 编译环境。若个别场景失败，只保留场景名、固定错误类别、汇总与退出码。复测时使用新的进程和新测试目录，避免复用上轮身份或回执。外部启动器负责其自身的日志和远端进程清理，驱动无法删除启动器已自行保存的内容。

## 网卡变更与中继错误

启用手机连接时，Windows 每 5 秒重新核对可用的局域网地址。自动选择网卡时，地址改变会重新监听并使未使用的旧配对码失效。指定某张网卡时不会自动转移到其他网卡。连接受限时仍可在设置里看到原地址和原因。Swift 客户端保存了配对时的地址，切网后若直连不可用且无可用中继，请重新配对。

中继错误和通知推送错误分开显示。握手被拒、证书、解析、超时等错误在中继正常响应后清除。正式模式拒绝将回环地址作为供手机访问的中继。旧的不兼容地址会停用，用户可明确移除或替换。不因中继地址无效删除原配对和局域网授权。测试模式使用回环模拟网络，中继测试结果不能说明公网连通性。
