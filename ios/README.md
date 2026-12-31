# MemoraX Work

原生 SwiftUI iPhone 客户端，最低支持 iOS 18。应用、通知服务和 Mac 之间的协议见 [移动端契约](../docs/MOBILE_CONTRACT.md)。客户端和扩展共用 [JarvisMobileCore](Packages/JarvisMobileCore/README.md)。Mac 和中继的部署步骤见 [中继说明](../relay/README.md)，手机上的「设置 → 操作指南」提供可搜索的中英文版本。

## 构建与运行

在项目的 `ios` 目录运行。脚本只在当前进程选择完整的 Xcode，不修改系统的 `xcode-select`。生成器只依赖 Python 3 标准库。Xcode 使用本地静态库目标直接编译 Core 源文件，无需下载 Swift 包。

```sh
bash build.sh
bash Tools/check-app.sh
bash Tools/capture-simulator-screens.sh
```

- `build.sh` 生成 `JarvisMobile.xcodeproj` 和共享 scheme，构建应用及内嵌通知服务，检查两个可执行文件与扩展类型。默认产物位于 `~/Library/Developer/Xcode/DerivedData/JarvisMobile-local/Build/Products/Debug-iphonesimulator/MemoraX Work.app`。可通过 `JARVIS_IOS_DERIVED` 指定构建目录，通过 `DEVELOPER_DIR` 指向其他 Xcode。
- `Tools/check-app.sh` 用模拟器 SDK 编译实际的状态管理、通知服务、语音控制器和 Core，在模拟器内运行独立检查程序。覆盖加密推送往返、无效密文安全回退与超时单次交付、断网重连、字段冲突、五分钟延迟确认、丢回执去重、Work 应答、记忆置顶、待办采纳、演示聊天、引导步骤，以及 16/24 kHz 合成 PCM 双向处理、打断与挂断。检查程序不接触线上账号。如果构建目录在桌面等受保护路径，建议设定 `JARVIS_STAGE_CHECKS=1`，将检查程序临时装进目标模拟器，执行后移除临时测试包。
- `Tools/capture-simulator-screens.sh` 动态查找 iPhone 18 Pro，等待开机完成后安装应用。按路由分别启动，等待渲染，核对截图前后 PID 并结束应用。通过 `JARVIS_SIMULATOR` 指定其他已安装 iPhone 名称或 UDID，通过 `JARVIS_CAPTURE_DELAY` 延长每次启动后的等待时间。脚本始终指定目标模拟器，其他已开机的模拟器不受影响。
- `Tools/VerifyScreens.swift` 通过 ImageIO 解码原始 PNG，检查分辨率、画面亮度与重复场景。在 视觉验收目录 (`output/ios-visual-audit/`) 生成 逐张清单 (`output/ios-visual-audit/manifest.json`)、启动记录 (`output/ios-visual-audit/captures.tsv`) 和六张 `review-01.jpg` 至 `review-06.jpg` 联系表。清单记录文件名、路由、外观、语言、尺寸、字节数、SHA-256、UDID 和 PID。

可在项目根目录直接构建。

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
python3 ios/Tools/project.py
xcodebuild -project ios/JarvisMobile.xcodeproj -scheme JarvisMobile \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' build
```

## 首次连接

1. Mac 端启用手机连接并生成配对码。手机扫码或粘贴一次性 `jarvis://pair` 链接，默认优先使用配对码中的 HTTPS/WSS 远程中继。若配对码也包含局域网地址，远程不可用时可回退到直连。仅含局域网地址的旧配对仍使用原地址，不会自动改投其他服务器。
2. 手机核对主机名称和 Ed25519 身份公钥 SHA-256 的前 12 字节。若中继要求鉴权，在确认页输入同一个 Bearer 令牌。配对链接、临时密钥与配对秘密不写入本机偏好。
3. 连接后可以在设置切换已配对电脑、管理中继、查看发件箱、打开操作指南或重看分步指引。断开保留配对以便下次连接。收到已认证的撤销事件时会清除对应设备的凭据和本地队列。

「设置 → 连接与中继」显示实际连接路径。展开「局域网备用连接」可以关闭备用直连，先前仅使用中继的偏好继续生效。连接页只有展开备用连接后才浏览附近的 `_jarvis-mobile._tcp` 服务。广播名称不能验证设备身份。更换自托管中继时先在 Mac 端配置，再在手机中输入相同地址和新令牌。编辑地址会清空原令牌，新连接的令牌和推送注册凭据按配对设备及中继地址隔离。

## 原生标签栏

底部三个标签使用 SwiftUI `TabView` 和 `Tab`，保留中英文标签与系统选中态。iOS 26 及以上采用系统浮动风格，支持随内容向下滚动收缩。引导期间保持展开。点首页顶部的 MemoraX Work 标题或右侧新建按钮可以打开新聊天，推荐问题位于输入框下方。

## 导航和显示

首页点顶部 MemoraX Work 或右上角编辑按钮进入新对话。未发送的内容随聊天保留，推荐语只预填输入框。记忆分类页点「‹ 全部」或再次选择底栏的「记忆」即可清空筛选并回到总览。切换到其他标签后再回来会保留原分类。私密记忆仅在 Mac 端管理。

内容卡片统一用 `tile(padding:)` 设置底色、边框和圆角，状态通过标题、图标和标签区分。系统标签栏、浮动按钮和输入框在新版系统使用原生玻璃，打开减少透明度时保留清晰边界。可运行[导航点击测试](Tools/NavigationUITests/README.md)和[视觉回归](Tools/ScreenMatrix/README.md)。

## 首次提示与重看

首次配对或进入本机演示后，可选「随用随学」或「跳过指引，直接进入」。首次进入聊天、待办、复盘、整理、Work、记忆、设置时，每个页面只介绍一到两处操作。点空白结束当前提示。「关闭所有提示」关闭后续自动提示。可在「设置 → 重看新手指引」单独重放某页，或关闭后重新打开「首次进入时提示」来重置进度。已看完旧版整套指引的用户不再自动弹出。演示进度不会覆盖正式设置。

聊天和任务的未提交文本仅在当前会话内暂存，切换聊天后按聊天恢复。关闭应用或切换 Mac 会清空这些输入。加入发件箱的操作按配对设备分别保存。离线新建聊天超过五分钟时，补充消息会等待首条消息确认和 Mac 分配正式编号。丢弃有后续操作的草稿前会显示连带丢弃数量。

「发起 Work」默认显示任务、智能体、目录和权限摘要。点「权限与记忆」展开详细选项。完全访问需要再次确认，每次新开任务均不会自动恢复完全访问。工作目录允许留空、绝对路径、`~` 或 `~/` 开头的路径。手机只校验格式，目录是否存在由 Mac 判断。

## 数据与权限边界

- 各 Mac 使用独立 UUID、身份密钥、公开的固定主机信息和受完整文件保护的发件箱。设备身份和访问令牌存入应用钥匙串，推送密钥使用共享访问组。中继 API 只收路由信息、认证材料和密文。通知注册在无令牌模式使用独立的随机凭据，禁止从会话或推送密钥派生注册材料。
- 使用 Core 的 `CalmStatusReveal` 延迟网络提示。连接中断超过 15 秒时提示离线。低风险更新自动重试，延迟超过五分钟的高风险操作必须重新确认。客户端按字段提交补丁，并按回执的 `chat_id` 关联离线创建的聊天。Work 的权限同时受 Mac 上限和智能体可用选项约束。
- 手机记忆总览展示人物、项目、任务和知识四类普通记忆，私密记忆只在 Mac 上查看。切换标签时保留当前搜索和分类。再次点击已选中的「记忆」会清空搜索、退出详情并回到总览。
- 语音使用 `AVAudioSession` 的语音聊天模式和带语音处理的 `AVAudioEngine`，转换为单声道 PCM16。Codex 使用 24 kHz，本地引擎使用 16 kHz。打断先同步停止本机播放，再由单一发送队列传递事件。模拟器使用合成输入，演示内容通过本地加密回环生成。RTT 是到 Mac 的往返时间，界面同时显示连接路径、网络质量和抖动，不推测各中继分段时延。
- 人物分组取决于主机返回的 `people_group`，缺省由 Core 归入朋友。在线 Work 计时使用主机提供的 `started_at`。旧主机缺少该字段时只展示最近活动时间。工具详情仅在主机提供 `tools` 时显示。
- Metal 着色器与点坐标帧沿用 Mac 的 `Aurora.swift`。触摸与键盘驱动光环，减少动态效果时保持静帧，低电量或 Metal 不可用时使用 Canvas。复盘山景根据查看设备当前时间自动切换清晨、白天、黄昏或夜晚。

## 签名和 Apple 推送

设备构建保留自动签名。为 `local.jarvis.mobile` 和 `local.jarvis.mobile.notification-service` 指定同一个开发团队，为两者启用 App Group `group.local.jarvis.mobile`，并在主应用 ID 上启用 Push Notifications。若团队必须更换标识符，需同步修改生成器、两份 entitlement、共享组和 Core 的访问组配置。设备上的 App Group 也用作 Keychain access group，只有通知密钥共享。主应用的 `aps-environment` 通过 `APS_ENVIRONMENT` 控制，Debug 取 development，Release 取 production，扩展本身不向 Apple 注册。

推送密钥在应用侧收紧为仅当前设备解锁时可读。共享组、解锁状态或解密校验不满足要求，或启用隐藏预览时，扩展只显示通用通知。应用从已认证密文重新获取路由，忽略外层未经认证的路由。开发证书和中继 APNs 密钥未配置时，继续使用加密待取队列。设置中的模拟通知使用一次性随机密钥执行真实加密解密，不向 Apple 发送请求。真实推送需要签名设备、用户许可及配置正确的中继。Apple 的 .p8 只留在中继的密钥存储中。

## 模拟器配对诊断

无启动参数时使用正常钥匙串。配对失败提示会区分身份、访问令牌、连接或发件箱。Debug 模拟器日志的 `local.jarvis.mobile / Pairing` 仅记录失败步骤与数字错误码。出现 `-34018` 时先核对应用签名及权限。共享推送钥匙串缺失不会阻断已验证的主连接，通知保持通用预览。

所有构建均要求设备身份成功写入钥匙串后才连接。仅在 Debug 模拟器显式传入 `--relay-token-file` 时，配对确认页从当前测试应用沙箱的 `tmp/jarvis-relay-token.json` 读取测试凭据，要求 `relay` 字段与邀请内地址完全一致，`token` 字段仅预填到安全输入框。文件读取后清理，仍须用户点「确认并连接」。请勿将凭据写入启动参数、截图或日志。

## 视觉路由和输出

正常启动不注入演示数据。在模拟器已安装应用后可单独检查一个状态。

```sh
xcrun simctl launch --terminate-running-process 'iPhone 18 Pro' local.jarvis.mobile \
  --demo --ui-route home-voice-high-latency --color-scheme dark --locale en
```

`--ui-route onboarding-ready` 可从随用随学开始，`tour-library` 进入重看列表。可用 `tour-home`、`tour-voice`、`tour-todo`、`tour-review`、`tour-dream`、`tour-work`、`tour-gate`、`tour-memory` 和 `tour-settings` 直接检查各页引导。其他非引导路由默认隐藏自动提示，便于独立截图。

截图脚本中以下 23 个路由均输出 `<route>-light-zh.png` 和 `<route>-dark-zh.png`。额外英文列中的路由另输出 `<route>-dark-en.png`，合计 54 张。

| 页面 | 明暗两套中文路由 | 额外英文路由 |
|---|---|---|
| 入门 | `onboarding-welcome`, `onboarding-pair`, `onboarding-ready`, `tour-home` | — |
| MemoraX Work | `home-aurora`, `home-chat`, `home-voice-listening`, `home-voice-high-latency`, `home-todos`, `home-review`, `home-dream` | `home-aurora`, `home-chat`, `home-todos`, `home-voice-high-latency` |
| Work | `work-list`, `work-detail`, `work-launch` | `work-list`, `work-launch` |
| 记忆 | `memory-overview`, `memory-people` | `memory-overview` |
| 设置和同步 | `settings`, `guides`, `weak-network-banner`, `sync-conflict`, `outbox-held`, `diagnostics`, `connection` | `guides` |

## 文件索引

- `JarvisMobileApp.swift`、`MobileAppStore.swift`、`DemoDesk.swift` 和 `RootTabView.swift` 负责启动、连接与同步、隔离的演示数据和页面路由。
- `OnboardingFlowView.swift`、`PairingView.swift`、`FirstUseTourOverlay.swift`、`MobileGuidesView.swift` 提供连接与指引。
- `HomeDeskView.swift`、`MobileChatView.swift`、`MobileTodoView.swift`、`MobileReviewView.swift`、`MobileDreamView.swift`、`MobileVoiceSheet.swift` 和 `VoiceController.swift` 实现 MemoraX Work 工作台。
- `MobileWorkView.swift`、`WorkLaunchSheet.swift`、`MobileMemoryView.swift`、`MobileSettingsView.swift`、`SyncConflictSheet.swift` 和 `PushDelivery.swift` 提供 Work、记忆、设置和通知处理。
- `Visuals/` 包含 `MobileAuroraView.swift`、`MobileBriefingArt.swift`、`MobileTheme.swift`、`MobileVoiceEmblem.swift`。应用图标沿用 Mac 的 MemoraX Work 图标资源。
- `JarvisNotificationService/` 包含通知服务、Info.plist 和签名权限文件。项目配置由 `Tools/project.py` 重新生成，修改构建设定时请优先改生成器。
