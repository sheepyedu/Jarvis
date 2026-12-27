# iPhone 渲染矩阵

从仓库根目录执行。需要完整 Xcode、iOS 27.3 模拟器运行时、Apple Silicon Mac 和 Python 3。首个参数必须指向专用的 iPhone 18 Pro 模拟器 `Jarvis-iOS-Dev72`。不要指定其他设备。输出目录必须是新路径。

```sh
export DEVELOPER_DIR="$(xcode-select -p)"
JARVIS_SIMULATOR_UDID=$(xcrun simctl list devices available -j | python3 -c 'import sys,json; (phone,)=[d["udid"] for k,r in json.load(sys.stdin)["devices"].items() if "iOS-27-3" in k for d in r if d["name"]=="Jarvis-iOS-Dev72"];print(phone)')
python3 -B ios/Tools/ScreenMatrix/run.py "$JARVIS_SIMULATOR_UDID" output/interop72/ios-matrix-repeat
```

如需在另一台开发机创建测试设备，使用 `xcrun simctl create Jarvis-iOS-Dev72 com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro com.apple.CoreSimulator.SimRuntime.iOS-27-3`，再执行上面的命令。

- `build.py` 将对应版本的 iOS 源码复制到临时目录，使用测试专属 Bundle ID 和 `Host.swift` 入口，去除 URL Scheme。用原生 `RootTabView`、原始页面和独立 `MobileAppStore` 渲染。每页只使用合成演示数据。
- `capture.py` 定义 34 个业务路由、两种语言、两种外观和 24 组额外字号，核心矩阵共 160 项。暗色专项另加中英各 8 个状态。最后另验中英文空 Mac 选择器，合计 178 项。手机设置不受影响。小号为 SwiftUI `.small`，常规为 `.large`，大号为 `.xxLarge`。同一应用进程分批生成各页，渲染后通过测试包内标记等待截图确认。使用 `simctl io` 截取模拟器原图，核对 PID 与页面 ID。每次测试结束时关闭专用模拟器。
- `OCR.swift` 用本机 Vision 识别原始 1206 × 2622 像素截图，另存 402 × 874 JPEG 证据和灰度摘要。状态栏和底部手势区不参与内容指纹。原图仅在临时目录保存。
- `report.py` 同时核对页面预期、目标文字及其坐标、亮度方差、主题和内容指纹。近似重复判定在 96 × 184 灰度图上进行。若两图平均亮度差不超过 5 且像素差超过 18 的比例不超过 0.9%，后图不计通过。目标文字需处在归一化千分坐标横向 6–994、纵向 58–985 之内。OCR 标签为可替代的原文片段，至少一项必须在同一文本框中匹配。记忆搜索页同时检查搜索词、命中卡片以及是否正确退出总览。
- `run.py` 保留异常帧，再用独立进程按原 ID 复测一次，不将重试计为新用例。`sheets.py` 调用已有 Core Graphics 校验工具生成抽样拼图。`summary.json` 和 `cases.jsonl` 以最后一次渲染记录结果，`initial/` 记录复测前的异常。
- 这是界面渲染回归。它不能证明实际触控、滚动、VoiceOver、配对鉴权或远程同步。字号只覆盖选定的 SwiftUI 动态类型，未穷举辅助功能字号。


## 深色与按钮专项

`IPH-161` 至 `IPH-176` 覆盖聊天历史、切换 Mac、配对、确认设备、编辑记忆、新建记忆、编辑待办和测试通知。为打开本地编辑器、搜索和项目分类，构建脚本只在测试副本的 `onAppear` 中设置合成记录、新建标志、搜索词或分类，实际 SwiftUI 表单和页面外观沿用生产视图。配对确认使用保留域名 `.invalid` 的合成邀请，仅检查界面。

除整页主题外，使用去除状态栏和手势区的 96 × 184 灰度图检测 5 个横向分区、12 × 4 小块均值和高亮像素占比。暗色页面分区均值上限 132，亮度高于 195 的像素不应超过约 2.8%。局部小块均值大于 195 时需排查。只允许在新手指引列表与待办编辑器中，右侧开关出现唯一、尺寸符合原生滑块的亮区，仍在结果中保留位置以便目检。

若保留旧版相同编号截图，可以运行 `xcrun swift ios/Tools/ScreenMatrix/Compare.swift 旧版目录 新版目录` 生成两张前后对比图及饱和蓝色连续区段统计。该统计基于 402 × 874 压缩截图，不能替代触摸范围或可访问性测试。


## 原生底栏验证

针对首次完成配对后的主页面，测试宿主只读当前测试窗口中公开的 UIKit `UITabBar`，记录四个标签标题、原生选中项和高度。报告按业务路由独立映射目标页，要求语言与标题顺序正确、当前选中的标题匹配、栏高度至少 44 点。首次配对、编辑器和弹窗没有独立底栏，不用背景栏作为该页面的通过依据。

`IPH-177` 与 `IPH-178` 专门覆盖还没有已配对设备的 Mac 选择器。该状态只有标题和新增操作两处文字，必须同时匹配这两个文本框，其他页面保留至少三个 OCR 文本框的密度检查。运行 `xcrun swift ios/Tools/ScreenMatrix/Compare.swift 旧版目录 新版目录 --navigation` 可比较新旧底栏。验证基于 Apple 的 [布局规范](https://developer.apple.com/design/human-interface-guidelines/layout)、[材质规范](https://developer.apple.com/design/human-interface-guidelines/materials) 和 [TabBarMinimizeBehavior](https://developer.apple.com/documentation/swiftui/tabbarminimizebehavior)。

## 人物关系布局回归

执行 `python3 ios/Tools/ScreenMatrix/check-people-layout.py`，脚本提取生产版的布局计算并在临时目录编译。测试覆盖 1 到 100 人中的 19 种人数、9 个尺寸、5 档缩放，以及未知、并列和递减热度。逐点核对最小 44 点触控区域、画布边界、相邻距离和热度排序。此项只验证几何布局；实际点按和页面层级由 [原生界面测试](../NavigationUITests/README.md) 验证。
