# Windows 智能体与终端

## 运行路径

| 客户端 | 聊天 | 会话恢复 | 权限与工具 |
| --- | --- | --- | --- |
| Codex | app-server 的 stdio JSON-RPC | 原生 thread/resume | 只读、工作区写入、完全访问。动态工具、原生 Goal、用户选项、打断、子智能体进展 |
| Claude Code | 双向 stream-json | --resume | 只读或完全访问。AskUserQuestion、控制请求、单次 MCP 进程 |
| Antigravity | agy acp | 按客户端能力使用 resume 或 load | 只读或完全访问。选项、权限请求、增量结果、MCP |
| DSH | dsh acp | 按客户端能力使用 resume 或 load | 三档权限，显式校验模型和推理等级。Goal 按 Mac 的多轮标记接续 |
| Orca | 终端和 Desktop 入口 | 交由原客户端 | 未声明聊天协议 |

在设置中可指定 CLI 或 Desktop 的实际可执行文件。npm 安装使用包声明的 JS 或可执行入口，避免将消息拼接进 cmd.exe。配置凭据通过主进程的受保护存储读写，设置页面仅返回 hasKey。更新 API 地址需重新输入密钥。远程会话沿用远端的客户端身份，不能使用本机密钥、历史、素材或记忆工具。指定协作组的远程 Codex 可以接收 board_read、board_post 两项授权。其他远程客户端没有本地 MCP 通道。远端使用 OpenSSH 已验证的主机密钥和批处理登录，要求用户先在远端部署相应 CLI。DSH 仅支持本机。

切换权限、工作目录、会话、凭据版本、主机或声明工具后，原生会话无法跨授权复用。Windows 终端及完全访问下的客户端以当前系统用户运行。工具可见性控制无法代替操作系统级的文件访问控制。

### Desktop 与聊天交接

本机 Work 标签可以在聊天、终端和 Desktop 之间切换。Desktop 选择器支持 Codex、Claude Code、Antigravity、DSH 和 Orca。选择桌面客户端不会切换当前聊天的智能体。窗口内记住最近 32 个会话的客户端选择，不把启动动作写到数据库。重载 Work 只还原聊天，打开 Desktop 面板或切换客户端只检查程序，点击「打开客户端」才请求启动。

- **准备交接**。确认电脑上已经安装客户端。自动查找失败时，使用面板上的设置按钮进入「智能体」，指定该客户端的 Desktop 可执行文件，再点「重新检查客户端」。指定的程序消失时，Jarvis 不会改用另一份安装。
- **继续编辑**。Desktop 和聊天共用同一份未发草稿。点击「复制文字」复制选区，未选中时复制完整草稿。需要时可以自己将外部回复粘贴到草稿中，点击「返回聊天」后核对。复制不含附件和历史记录，Jarvis 不会自动读取剪贴板、向外部客户端发送指令或替用户批准操作。
- **返回原会话**。运行中的聊天、待确认请求、附件和已打开的终端仍属于原 Work 会话。切换 Desktop 不会清除这些状态。使用外部程序前请核对它自己的账号、目录与权限。独立程序可以复用现有窗口，系统确认进程启动无法证明外部会话或目录已经切换。
- **界限**。macOS 的 `WorkDesktop.swift`、`DesktopCatalog.swift` 和 `DesktopChannel.swift` 包含原生目标选择、历史读取、前台窗口或后台协议接续。Windows 可以启动程序、手动交接和通过 CLI 续接下述原生记录。没有接管外部窗口。远程 Work 会话没有本机 Desktop 入口。

### 在原来的会话中继续

1. 在本机 Work 切到 Desktop，选择客户端，再点「已有会话」。按标题或目录搜索，打开记录。设置了工作目录的标签只显示该目录下的会话。列表每次最多 20 条。历史从末尾打开，每次向前最多读 32 条。
2. 核对会话、目录和权限。输入内容后按 Enter 查看确认，Shift+Enter 换行，Esc 取消。点击「确认发送」才通过本机 CLI 续接。历史记录与手动交接的编辑框各自独立。只发送这次输入，不附带 Work 草稿、Jarvis 记忆、附件或密钥。原客户端可以按其权限访问它自己的上下文和文件。
3. 遇到客户端登录失效、额度不足、网络中断或版本变化，先在客户端核实执行结果，然后刷新。Jarvis 不会自动换一个会话重试。若另一个标签正在发送，等它结束后刷新再操作。正在运行的会话可以停止，已完成的外部操作不会被撤销。

| 客户端 | 可用范围 |
| --- | --- |
| Codex | 读取本机记录，续接时复核原会话、账号范围和工作目录。当前支持 OpenAI 提供方 |
| Claude Code | 读取项目 JSONL，以原会话 ID 续接 |
| DSH | 读取会话目录。权限模式和模型必须兼容 |
| Antigravity | 从本机摘要数据库读取可用记录，续接依赖兼容客户端 |
| Orca | 已有会话只读。也可使用手动交接 |

仅在主动打开后查询本机目录。排除 Jarvis 已托管的会话及无法核验明确账号的记录。没有账号标签的记录按配置目录隔离。若在同一目录原地切换账号，Jarvis 可能无法判断旧记录的实际归属。共用电脑时请分开使用系统账号与客户端档案。未将第三方历史批量写入 Jarvis 聊天、记忆或手机。

原生记录用例为 `ui-native-history.cjs`。Windows 普通启动验证由 `ui-native-codex.cjs` 驱动，最后一个参数选择 `codex` 或 `claude`。两个程序均要求独立测试根目录内的 CLI 副本。临时配置通过本机模拟服务应答，验证退出重启后仍能读取原会话，不能代表云服务在线。

主进程在 `agents.desktop` 的 `inspect` 和 `open` 操作中复核已有 Work 会话的 ID、原智能体和目录。手机、远程、已归档、已删除或上下文不符时拒绝请求。启动程序使用独立参数列表，未传入提示词、附件路径、会话标识或 API 密钥。运行环境保留 Windows 系统目录、用户目录、命令搜索路径和无认证信息的代理配置，去除模型服务凭据与 Electron 启动开关。

运行 `node --test tests/agents-desktop.test.cjs` 检查程序发现、配置失效、上下文隔离、并发启动和失败恢复。已打包的 Windows QA 版本运行 `node tests/ui-run.cjs desktop1 desktop`，覆盖五个选择、手动交接、草稿独立性、终端保持和小窗分屏。QA 不启动外部桌面程序，复制验证使用内存替身。实际安装路径、账号登录、已有窗口复用和系统剪贴板仍需在授权的 Windows 环境中分别确认。

### Dreaming 和隔离任务

生产环境采用 Mac DreamHarness 的 Codex 一次性执行路径。每次请求创建独立目录，忽略用户配置，使用只读沙箱，关闭用户钩子、插件、网页搜索、Shell、子智能体、图片查看、Goal 和非必要功能。只有本轮声明的 Jarvis 工具获准无人值守调用。CLI 的 MCP 子进程通过带单次凭据的本机回环通道向主进程提交请求。会话结束时关闭监听并销毁临时文件。工具口令仅在环境中传递。授权须在主进程再核对一次。

本机 Codex 0.172.0 未在 thread/start 响应中确认 isolatedDynamicTools。单独设置只读时仍能看到通用工具。以空配置配合回环模拟 Responses 服务验证专用执行路径后，模型可见本次声明的 lookup、三个通用 MCP 资源发现/读取工具与 request_user_input。此桥接器没有发布资源，非交互 CLI 无法在默认模式发起用户问题。Dreaming 需要未被这类选项阻塞的工具回执。

### 通信

createAgents 接受主进程的 root、sandbox、emit、getSecret、setSecret。run 接收 id、chatId、agent、access、model、effort、prompt、history、cwd 以及可选 sessionId、host、goal、attachments、system、dynamicTools、onTool。成功返回 text、sessionId、usage 和 goalStatus。隔离任务没有可复用的 sessionId。出现错误、拒绝授权、空回复或异常退出，必须由调用方按失败处理。

| 事件 | 主要字段 | 行为 |
| --- | --- | --- |
| delta | text | 增量追加，最终快照去重 |
| attachment | file | 已完成的本机生成图片，限定工作目录与 Codex 图片输出目录 |
| progress | text | 展示一段面向用户的阶段说明 |
| tool | id、name、status | 同一调用的开始和结束使用同一标识 |
| subagent | agentId、status、text | 与主回复分离 |
| session | sessionId | 客户端已确认原生会话 |
| question | requestId、questions、approval | 同时只能提交当前显示的一组问题 |
| questionClosed | requestId | 取消对应问题 |
| goal | status、objective | 原生状态或 DSH 目标状态 |
| usage | usage | 沿用客户端用量结构 |

主进程使用 answer 并传入运行 id 和 requestId。普通问题在 answers 对象中以问题 id 为键，值为选项文字或文字数组。授权请求使用 accept 布尔值。steer 使用 id、text。goal 使用 id、status。停止时通过 cancel(id) 终止当前通道。

终端使用 node-pty 和 xterm，通过 terminalStart、terminalInput、terminalSize、terminalStop 调用。所有命令使用同一终端 id。主进程 terminal 事件的 type 为 data 或 exit，分别携带 data 字符串或 exitCode 和 signal。

## 回归

在 windows 目录运行以下命令。在 Windows 上先把 JARVIS_TEST_ROOT、TEMP、TMP 指向同一个专用测试目录。

```powershell
node --test tests/agents.test.cjs tests/agents-terminal.test.cjs
```

若安装了独立的 Codex 原生可执行文件，可启用额外的真实协议测试。它使用临时空 HOME、临时 CODEX_HOME、合成密钥、回环地址的 Responses 应答器，不需要登录。该脚本需独立测试进程，不要在已有的桌面应用内加载。

```powershell
$env:JARVIS_OFFLINE_CODEX = "C:\Tools\codex.exe"
node --test tests/agents-codex-offline.test.cjs
```

测试配置下的模拟器经真实子进程和 JSONL 通道传输，不启动实际客户端。可以分别输入「模拟提问」「模拟工具」「模拟子智能体」「模拟错误」「模拟慢速」「长回复」「模拟审批」。示例命令审批仅在完全访问时显示。创建定时任务需要单独确认时间、频率和内容。真实 CLI 回环测试覆盖原生工具调用、选项回传、Goal、恢复后再次调用工具及只读 MCP。模拟器用于 UI 和故障回归，不证明已登录服务、真实 SSH 或外部 Desktop 的兼容性。


### Windows 界面与终端

使用统一的测试入口执行四客户端界面回归。此命令需要已打包应用、临时用户目录以及测试脚本所在目录可用的 Playwright Core。

```powershell
node tests/ui-run.cjs clients1 clients
```

测试覆盖按钮提交、换行、权限切换、切离待回答会话后恢复、同意和拒绝、工具进展、子智能体、补充指令、停止、额度错误重试、长文本滚动、Goal、Desktop 入口、终端和公告板。对应的 QA 终端在 Windows 用系统控制台承载固定应答器，仅处理 pwd、echo 和 exit，其他输入照原文显示。真实终端测试还应核对输入 exit 后后台的 ConPTY 工作线程是否退出。

## 主会话与团队授权

主会话通过 team_create 建组，work_targets 枚举已保存的 SSH 主机和有权使用的组。work_dispatch 只可向本主会话创建的组或用户明确加入的组派发任务。team_members 仅列本会话派发的成员。组内成员通过 board_read 和 board_post 共享公开进展。它们无法取得父会话的历史、私密记忆、附件或同级任务的回执。

指定 server_id 时，确认框会显示主机、工作目录、客户端、任务和共享公告板信息。发送前会再次检查目标。拒绝、取消或在等待时移除目标都不会启动工作进程。未指定远程目标的常规派发保留原流程。普通聊天和语音工作流使用各自的批准控件。定时任务和手机受限会话不提供派发工具。

首轮完成后，原会话收到通知。work_result 读取本次派发绑定的原始回复，后续在 Work 中的独立追问不会替换回执。子会话派生出的分支不继承派发关系。Claude Code 通过 MCP 调用 Jarvis 工具时使用客户端的原生工具标识，桥接层不重复计数。

### 可选的集成测试

```powershell
node --test tests/agents-team.test.cjs
node tests/agents-stress.cjs
$env:JARVIS_OFFLINE_CLAUDE = "C:\Tools\claude.exe"
node --test tests/agents-claude-offline.test.cjs
```

团队测试走真实 SQLite 与主会话派发流程，所有客户端与远程主机均由隔离进程模拟。Claude Code 离线测试使用指定的原生可执行文件、临时空配置目录和本机模拟 Messages API，核验流式回复、会话恢复、用户问答及一次 MCP 调用的实际回执和显示计数。Windows 运行前设置 JARVIS_TEST_ROOT 指向隔离测试目录。脚本不使用用户的登录配置。

## SSH 远程终端和恢复

普通 SSH 工作会话沿用用户保存的主机、用户名、端口、身份文件和项目目录。请事先确认该主机已通过 Windows OpenSSH 的主机密钥校验，并且能使用密钥进行非交互登录。遇到未知指纹或指纹变化时，Jarvis 会停止连接。远端需要具备 Python 3、POSIX 终端和本机回环网络。要使用 Codex、Claude Code 或 Antigravity，请先在该服务器上安装并授权对应客户端。

1. 在「设置 → 远程服务器」中保存主机，选择对应的「远程服务」。查看本地状态不会发起 SSH 请求。
2. 已有服务时选择「连接已有服务」。此操作只检查远端服务身份并在验证成功后关联。需要首次部署或更新时选择「安装或更新」，核对目标后再次确认。
3. 部署使用项目现有的 JarvisRemote 脚本与 Codex 读取模块，目标为该用户目录下的 `~/.jarvis-remote`。检查文件摘要、服务身份和可用性后切换版本。仍有活动会话时延后更新。不会安装其他软件或更改 SSH 信任设置。
4. 在 Work 里选择已关联的主机，再打开终端。关闭页面会断开本机连接。之后打开同一工作会话、同一客户端和权限下的终端，或点「重新连接」，即可恢复远端进程并回放最多 2 MB 的历史输出。连接中断后不会自动重发上一次未确认的输入。
5. 要实际停止命令，请在终端中点击「结束终端」并确认。断开服务关联只停止本机使用该服务。若希望停止所有正在运行的任务，请先逐个结束远端终端。

聊天仍使用 SSH 直连远程 CLI，从而支持原生 Goal 与工具交互。终端服务的访问令牌仅由远端本机读取。SSH 桥只代理服务状态和终端操作，远端不获得 Windows 本地存储、账号或记忆。

测试可运行 `node --test tests/agents-remote.test.cjs`。Windows QA 中的远程连接使用内存模拟器。在 macOS 上另会创建临时空 HOME，使用仓库的原始服务脚本实际安装、激活、重复安装和恢复本机 PTY。该测试仅替换 SSH 传输，并于结束后停止自己的临时服务。未对用户服务器执行部署。

已配置 Windows 界面测试环境后，可运行 `node tests/ui-run.cjs remote1 remote`。测试会检查独立用户目录、隔离标志和空主机列表，再使用保留域名 `qa.invalid`。验证项包括含中文和空格的安装目录、四项资源清单、取消安装、关联和断开服务、远端会话的记忆与附件限制、终端重连、缩放及结束。此测试不能验证网络可达性或真实 SSH 登录。

## 从主会话组建协作组

work_team 可为当前首页会话建立协作组、命名成员及建立分区公告板。写入需有稳定的 request_id。先检查审批卡上的主机、成员、记忆和分区，再确认一次。拒绝后不会产生半个团队。成员的本地记忆默认关闭，远程不得启用。组建与派发分别处理，执行任务使用 work_dispatch。远程主机和身份配置改变后，需重新核对派发目标。

在 Work 里点击「公告板」切换分区、建立或改名公告板。不同公告板保留独立草稿。只有明确提交的进展参与共享。真实远程客户端的支持范围与授权条件仍按上方说明。
