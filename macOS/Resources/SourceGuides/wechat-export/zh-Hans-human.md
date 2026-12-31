# 微信

支持离线本地桥接自动同步，或直接导入明文导出文件。

来自第三方的连接器。请核对发布者和读取范围，避免泄露个人信息。

## 操作步骤

![微信](../../GuideImages/wechat-export/zh-Hans.svg)

1. 下载并解压 · 点击「下载完整工具包」获取并解压 wechat-export.zip 到固定目录（例如 ~/Applications/wechat-export/）。包内已自带双击 .command 启动器与后台桥接器 JarvisWeChatBridge.app。

2. 先配置系统权限与前置工具 · 安装 Xcode 命令行工具（终端运行 xcode-select --install 提供 lldb）；再点下方「打开完全磁盘访问」（系统设置 → 隐私与安全性 → 完全磁盘访问权限），一次性将「终端 (Terminal)」和解压目录里的「JarvisWeChatBridge.app」都添加并打开开关，随后重启终端。

3. 安装环境与提取密钥 · 依次双击「1-安装环境.command」（自动复用 MemoraX Work 内置 Python 与离线依赖并体检）和「2-提取微信密钥.command」（按提示在临时窗口扫码并点开 1–2 个聊天，完成后重开官方微信）。首次遇到 macOS 安全提示时，右键点文件选「打开」即可。

4. 开启后台自动同步 · 双击「3-开启自动同步.command」，自动安装定时任务并持续更新 ~/.local/share/jarvis-wechat-bridge/messages.jsonl（前面已授权 JarvisWeChatBridge.app，可直接一次通过）。

5. 绑定到 MemoraX Work 并自动同步 · 回到 MemoraX Work 微信详情页点「使用桥接文件」（或点「选择导出文件」导入 CSV / JSON / JSONL / ChatLab），勾选确认后点「连接并同步」。此后 MemoraX Work 运行时会按「同步方式」间隔（默认每 20 分钟）自动同步最新微信聊天。

6. 管理与格式说明 · 可随时双击「环境体检与管理.command」体检、单次导出、查看或卸载后台任务（也兼容 ./install.sh 与 ./scripts/*.sh）。明文文件支持 UTF-8 CSV、JSON、JSONL 与 ChatLab JSON（最大 64 MB），自动跳过空文本行。

## 同步与隐私

默认每 20 分钟在 MemoraX Work 运行时更新。开启「用于 MemoraX Work」后，相关记录可用于检索、整理和复盘，可能发送给所选模型。可在详情页暂停或断开。
