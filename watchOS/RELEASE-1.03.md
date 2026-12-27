# Jarvis Pulse · Apple Watch 1.03 (72)

手表应用与表盘小组件同为 1.03（72），最低系统 watchOS 11。本次更新解决两个问题：打开待办时优先显示本地快照与尚未确认的操作，同步过程中收到的新变化会合并到下一轮读取。进入待办页、回到前台、iCloud 文件变化都会触发更新。应用运行时每 30 秒补查，系统挂起应用、网络或 iCloud 传播可造成额外延迟。

## 在模拟器查看

1. 在 Mac 安装完整 Xcode 和 watchOS 模拟器运行时，本版使用 Xcode 27.3 与 watchOS 27.3 验收。解压 Apple Watch 模拟器包，找到 `JarvisWatch.app`。
2. 在终端进入该应用包所在的目录。运行 `xcrun simctl list devices available`，找到一台 Apple Watch 模拟器并复制括号中的 UDID。将下方变量替换为这个 UDID。模拟器已经启动时跳过第一条 boot 命令。

```sh
WATCH_UDID='在这里填入手表模拟器 UDID'
xcrun simctl boot "$WATCH_UDID"
xcrun simctl bootstatus "$WATCH_UDID" -b
xcrun simctl install "$WATCH_UDID" ./JarvisWatch.app
xcrun simctl launch "$WATCH_UDID" com.jarvis.pulse
```

3. 在 Xcode 的 Device Hub 选择这台手表，查看三步引导。未接入 iCloud 时待办页会显示同步指引。模拟器包仅用于模拟器，无法装到实体手表。

## 在实体手表安装并连接 Mac

1. 取得本次发布的源代码，进入 `watchOS` 目录。准备可配置 iCloud Documents 的 Apple 开发团队，以及与 Xcode 配对的实体手表。
2. 复制 `Signing.xcconfig.example` 为 `Signing.local.xcconfig`，填写自己的团队 ID、应用包名和 iCloud 容器 ID。运行 `python3 Tools/project.py`，再打开 `JarvisWatch.xcodeproj`。确认 JarvisWatch 与 JarvisWatchWidgets 两个目标使用同一团队和同一 iCloud Documents 容器。选择 JarvisWatch 方案及配对手表，在 Xcode 运行。
3. Mac 与手表使用同一 Apple 账号，启用 iCloud 云盘。在 Mac 的 Jarvis 1.03 中打开「连接器 → Jarvis Pulse · Apple Watch 同步」，点「容器设置」核对 ID 与手表签名一致，打开同步并点「立即同步待办」。
4. 在手表左滑进入待办，点左上角刷新。选择一条测试待办，点圆圈标为完成。在 Mac 查看结果，再在手表用「撤销完成」核对回传。待确认操作会在恢复连接后重试。
5. 录音前请先征得在场人员同意。首页点波形并允许麦克风访问，点方块结束。再左滑到设置可查看录音和同步状态。录音文件与时间线经 iCloud 传到 Mac，在 Jarvis Pulse 连接器查看导入情况。表盘中的录音和待办小组件可在编辑表盘时添加。

手表与 Mac 通过共享的 iCloud 云盘容器交换待办和录音，独立于 iPhone 的远程中继，无需手机中继令牌。文件不使用手机 RPC 的应用层加密。默认排除私密待办，WidgetKit 决定表盘刷新的具体时间。设备签名、实际云端传播、麦克风及常亮屏体验仍需在实体手表核验。更多说明见 [Watch 手册](README.md)。

## English quick start

- **Simulator.** Unzip the watchOS simulator build and use the commands above with an Apple Watch simulator UDID. Select that watch in Device Hub. The simulator package cannot be installed on a physical watch.
- **Physical watch.** From the source release, copy `watchOS/Signing.xcconfig.example` to `watchOS/Signing.local.xcconfig`. Set your development team, bundle ID and iCloud container. Run `python3 watchOS/Tools/project.py`, open `watchOS/JarvisWatch.xcodeproj`, verify that both targets share the same iCloud Documents container, then run JarvisWatch on your paired watch.
- **Sync.** Use the same Apple Account and iCloud Drive on both devices. In Jarvis for Mac, go to Connectors → Jarvis Pulse, check the container ID, enable sync and choose “Sync to-dos now.” Swipe left on the watch and refresh. Complete and undo a sample task to verify the round trip.
- **Record.** Ask for consent first. Tap the waveform and grant microphone access, then tap stop. Review the transfer in Settings. Watch files travel via iCloud Drive, independently of the iPhone relay. Widget refresh and actual cloud delivery depend on the system.
