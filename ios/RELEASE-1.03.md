# Jarvis Mobile 1.03（72）

iPhone 首页、Work、记忆和设置使用原生标签栏。打开「记忆 → 人物 → 人物关系」查看关系图，点姓名切换人物，点列表图标切换视图。再次点底部「记忆」回到总览。点首页顶部 Jarvis 可以开始新对话。

## 在 Mac 上预览

下载名称含 iOS-Simulator 的 ZIP，在已安装完整 Xcode 和 iOS 模拟器运行时的 Apple Silicon Mac 上解压。打开终端并进入含 JarvisMobile.app 的目录。用 Xcode 的 Device Hub 启动一台 iPhone 模拟器，确认只有目标 iPhone 处于启动状态。若同时开了多台，请将下方 booted 替换为目标设备的 UDID。

```sh
xcrun simctl list devices booted
xcrun simctl install booted ./JarvisMobile.app
xcrun simctl launch booted local.jarvis.mobile --demo --locale zh --color-scheme dark
```

演示数据只在本机显示。要连接自己的 Mac，请退出演示，再从模拟器主屏幕打开 Jarvis。模拟器包无法安装到实体手机。

## 在 iPhone 上运行

1. 下载此版本源码，在完整 Xcode 中打开 ios/JarvisMobile.xcodeproj，选择 JarvisMobile。系统最低版本 iOS 18，开发验收使用 Xcode 27.3 和 iOS 27.3。
2. 在应用及通知扩展两个目标选择自己的签名团队，使用已注册且唯一的应用标识。扩展标识须以主应用标识加点号开头。将两个目标、通知服务和共享钥匙串代码中的 group.local.jarvis.mobile 统一换成团队已登记的同一 App Group，同时核对签名授权。使用推送时启用 Push Notifications，中继的 APNs bundle ID 填主应用标识。连接 iPhone，选中实体设备并运行。重新生成工程会重写构建设置，持久改动请同步到 Tools/project.py。
3. 在 Mac 版 Jarvis 1.03 的「设置 → 手机端」启用连接，填入自己部署的中继 HTTPS 地址和访问令牌。生成一次性配对码，在手机上扫码，或粘贴配对链接。核对电脑和指纹后，按提示单独输入中继令牌。不要分享配对信息。
4. 在「设置 → 连接与中继」确认连接方式。手机优先使用远程中继。仅在提供备用地址且允许直连时才回退至局域网。给自己新建一条测试待办，在 Mac 确认后勾选完成，回到手机核对结果。工作任务由在线的 Mac 执行。

## 缓存和实时更新

完成首次同步后，按 Mac 配对加密保存少量标题、普通待办和分组状态。上限 2 MiB，读取期七天，缓存可被系统清理。聊天正文、记忆正文、头像、报告和私密记忆不进入这份预览。待发送内容另存于受保护的发件箱。在线事件经加密连接更新，前台每约 15 秒补查遗漏，断档会重新请求快照。离线时无法获知远端撤销。系统挂起应用时后台更新及通知受 iOS 调度限制。

## English quick start

On an Apple Silicon Mac with Xcode, boot one iPhone simulator and run the commands above from the extracted directory. Replace zh with en for English. Launch again without demo arguments to pair. For a physical phone, build the source with your own signing team, unique app and extension bundle IDs and a shared App Group. Enable push entitlements if configured. In Jarvis for Mac, open Settings → Mobile, configure the HTTPS relay, then scan the one-time invitation. Verify the host, enter the relay token separately and check a test task on both devices. The encrypted launch preview is per pairing, expires after seven days and excludes message and memory bodies. Live events and foreground catch-up keep it current.
