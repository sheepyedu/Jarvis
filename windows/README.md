# Jarvis for Windows · x64 预览版

Windows 客户端与 macOS 客户端共享部分 Python 读取器、远端服务和实时语音桥。窗口、聊天、权限、工具调用、记忆和调度由 Windows 端实现。应用基于 Electron、React 和本地 SQLite。开发构建使用 1.3.0 作为 Windows 包内部版本号，功能基线为 macOS 1.03。

[R9 双端对照与验证](docs/parity-r9.md) · [先前的 Windows 复审](docs/acceptance.md) · [实机视觉记录](docs/visual-round7.md) · [上轮结果](docs/polish.md) · [逐页对照](docs/audit-parity.md) · [分屏与恢复](docs/work-resume.md) · [导入人物](docs/people-import.md) · [首次复核](docs/dream-review-parity.md)

## 开始使用

1. 将整个 ZIP 解压到可写的本地目录。保留 DLL、语言包和 resources 的相对位置，双击 Jarvis 文件夹中的 Jarvis.exe。当前预览包未做 Windows 代码签名。请先比对随附的 SHA-256。
2. 点击侧栏左下角进入设置。检查希望使用的客户端是否已安装、登录且路径正确。没有独立 CLI 的电脑也能打开界面、管理本地资料。AI 聊天需要对应客户端，Dreaming 和录音整理需要 Codex CLI 及可用的模型配置。程序内含运行所需的 Node 和 Python 环境，外部客户端按各自依赖安装。
3. 在「连接器」选择来源，只授权需要的范围。需要先过滤数据时，在首轮同步之前设置 Hook。测试用 Hook 默认为关闭。核对同步结果后，在「整理」选择首次 Dreaming。模型处理可能产生用量。
4. 在 Work 新建标签，按需选择主机、客户端、权限及记忆范围。从标签拖到另一栏左侧或右侧可分屏，拖中间分界线调整宽度。也可以使用右上角的分屏按钮切换左右或上下排列，调整顺序。远端 Work 不提供本机记忆或附件。
5. 在设置中按需打开「连接 iPhone」，用手机扫描新生成的配对码。默认关闭。Windows 不提供 Apple Watch 入口。
6. 点击左上角铃铛可查看未读和最近通知。选择一条回复可返回原会话。进入设置的「通知详情与送达检查」，可测试通知、为当前用户注册快捷方式并控制预览。默认不显示详情。
7. 关闭窗口会保留托盘进程以执行计划中的任务。可从托盘图标唤回或选择退出。试用结束后，先退出再移动程序目录。

## 资料、权限和使用边界

- 执行文件和个人资料分开。普通模式使用当前 Windows 用户的应用数据目录，默认是 `%APPDATA%\Jarvis\Local`。其中有聊天、记忆、来源、配置和工作区。请勿将它当成安装包分发。凭据依赖 Windows 用户保护，复制数据库不会把另一台机器的凭据变成可用登录状态。
- 暂不提供 Mac 数据目录的原样迁移。源数据可按账号选择和导入，Windows 交换文件只包含已经过滤的来源记录。Apple 原生来源、消息、浏览器、录音及企业服务见[连接器清单](docs/connectors.md)。
- 多账号客户端、外部应用 Desktop、实时语音、手机配对与远程工作都依赖实际配置。测试响应器仅在显式启动隔离 QA 模式时使用。聊天中允许完全访问、或在终端运行命令时，需要自行判断对本机和工作目录的影响。
- Enter 发送，Shift+Enter 换行。Ctrl+K 搜索、Ctrl+L 回到当前输入框、Ctrl+N 新建、Ctrl+B 切换侧栏。工作区输入 `/schedule 任务内容` 后先核对指令、权限、时间与频率，再保存。任务继承对应 Work 会话的能力，切换主机、客户端、目录、权限或归档后会重新核对。普通定时任务走独立的只读执行路径。
- 语音通话只在开始后请求麦克风权限。使用 Windows Speech 前检查语言包。测试窗口中的样本和模拟断网按钮不会出现在正常使用界面。

## 开发、验收与排查

| 文档 | 内容 |
| --- | --- |
| [构建](docs/build.md) | 锁定依赖、离线缓存、Windows 资源和组装流程 |
| [智能体与终端](docs/agents.md) | 原生会话、Desktop、CLI 协议、交互、原生 Goal、远端进程、ConPTY |
| [记忆与任务](docs/life.md) | 证据、权限、首轮与增量、报告、调度和恢复 |
| [连接器](docs/connectors.md) | 31 个入口、Windows 适配差异、账号与 Hook |
| [语音](docs/voice.md) | 三个引擎、采样率、打断和故障处理 |
| [手机](docs/phone.md) | 加密配对、撤销、权限和网络 |
| [实机验收记录](docs/todesk-life.md) | 经 ToDesk 逐步检查的操作、观察和复测 |

`tests/ui-run.cjs` 只在独立的 QA 根目录运行。可选套件包括 navigation、hidden-stream、desktop、inbox、clients、guards、chat-queue、content、remote、history、guide、life、alarm、voice、connectors、phone、speed、parity、boards、journal、commands、drafts、recent、races、firstclick、focus、unsent、sidebar、appearance、sort、scale、conversation、split 和 voiceprefs。每次运行需要不同的 tag。真实登录用户的凭据保护服务用于配对测试。production 用单独的 `tests/ui-production.cjs`，正常模式启动并指定临时用户目录。全程勿将个人数据目录作为测试根目录。


### 第二轮复审

- [逐页对照和功能差异](docs/audit-parity.md) · [Windows 连接器适配清单](docs/connectors.md)
- [会话、定时任务与中断恢复](docs/audit-recovery.md) · [手机、语音和来源过滤](docs/audit-mobile.md)
- [Computer Use 实测与尚待复核的输入行为](docs/visual-round2.md)

窗口的右上角关闭按钮在正常模式会收起到托盘。在隔离测试模式下会退出应用。两条入口分别测试。工作目录外的旧草稿附件如果缺少文件身份证明，需要重新选择。已归档的会话队列不会自动启动。打开原会话后可手动继续。

[第二轮 Windows 实机复审汇总](docs/windows-recheck.md)


### 第三轮复审

- [实机复测与限制](docs/acceptance.md) · [Computer Use 逐步记录](docs/visual-round3.md)
- [会话内查找、引用与代码操作](docs/conversation.md) · [大列表读取与编辑](docs/scale.md)
- [Swift 客户端与 Windows 互通测试](docs/phone.md) · [语音配置与设备检查](docs/voice.md)

侧栏左上方点击编辑按钮可增减、拖动或上下移动入口。Ctrl+1 至 Ctrl+9 随排序切换，拖动边界调宽，双击还原。Ctrl+, 打开设置，Ctrl+Shift+T 新建待办。Ctrl+F 查找当前会话，Ctrl+K 搜索全部对话。按 Esc 关闭搜索后可从原选区继续输入。首页有未发送文字时，点新对话会带入编辑器，切到已有普通会话则另存草稿。
