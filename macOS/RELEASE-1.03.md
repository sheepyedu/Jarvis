# 奇异点 Oddot for Mac 1.03（74）

从旧版首次升级，请先看[迁移和签名清单](../docs/UPGRADE.zh-CN.md)。本版使用新的应用标识和资料目录。Mac 负责保存资料、处理对话和执行 Work。手机网关和奇异点 Pulse 手表同步可以分别启用。

## 安装与启动

1. 使用 Apple 芯片 Mac 和 macOS 26 或更高版本。下载 Oddot-1.03-74-macOS-arm64.zip 和同名 .sha256 文件，放在同一目录，执行下列命令核对安装包。

   ```sh
   shasum -a 256 -c Oddot-1.03-74-macOS-arm64.zip.sha256
   ```
2. 等待已有任务完成并退出旧版。解压后把 Oddot.app 放入「应用程序」，只保留一个在用副本。构建使用本地签名，未做 Apple 公证。确认下载来源可信再按系统提示打开，必要时在「隐私与安全性」重新授予所需权限。升级无需删除已有资料。
3. 在 Mac 登录要使用的智能体客户端，打开 Oddot，添加常用连接器。手机和手表可以分别连接。

## 切换连接器市场

在「连接器 → 导入连接器」上方选择「奇异点市场」或「旧版市场」。奇异点市场暂不可用时，点「切换到旧版市场」即可浏览公开目录。选择会保存在这台 Mac 上。切换市场不会重置已连接账号或同步设置。

「下载定义」只安装经过校验的配置和指南。使用具体服务时仍需按提示授权。独立工具包由发布者另外提供，旧版市场不接受客户端投稿。

## 连接 iPhone

1. 在「设置 → 手机端」打开手机连接。要从外网使用，先在自己控制的服务器部署 [Oddot Relay](../relay/RELEASE-1.03.md)，填写 HTTPS 地址和令牌，确认中继已连接。
2. 生成一次性配对码。在 iPhone 扫码并核对电脑和指纹。若启用令牌，请在 Mac 使用「复制中继令牌」，通过安全方式在手机确认页单独填写。该按钮会在 60 秒后清除仍未被覆盖的剪贴板内容。
3. 在已配对设备一栏核对「远程中继」状态和 Work 权限。默认优先中继，若提供了局域网地址也可备用。关闭 Mac 的 Wi-Fi 前应确认另有网络连接。建议仅将手机切换为蜂窝网络，创建一条测试待办，核对 Mac 是否收到。
4. 需要停用设备时在 Mac 撤销。设备离线时收到撤销前可能还能看到本机缓存。Mac 睡眠或退出时无法执行新任务。

## 连接 Apple Watch

1. 安装 [Oddot Pulse](../watchOS/RELEASE-1.03.md)。Mac 和手表使用同一 Apple 账号并开启 iCloud 云盘。
2. 打开「连接器 → Oddot Pulse」，检查共享容器标识，授权后点「立即同步待办」。在手表待办页刷新、完成一项并撤销，核对 Mac 的变化。
3. 录音前请征得参与者同意。开启录音同步和音频处理前核对保存位置、麦克风权限及所选模型可访问的内容。手表与 Mac 独立使用 iCloud 文件，不需要手机令牌。

## English quick start

Choose Oddot or Legacy under Connectors → Import connectors. The Mac remembers your choice. Legacy offers read-only browsing and downloads. Getting a definition installs the guide and configuration only. Existing accounts and sync settings stay in place.

On an Apple Silicon Mac running macOS 26 or later, verify the checksum, quit the existing app and move Oddot.app to Applications. This build is ad hoc signed and has not been notarized by Apple. In Settings → Mobile enable the gateway, configure your HTTPS relay and scan a one-time invitation. Confirm the host and enter the token separately. Check the device access limit. For Watch, enable iCloud Drive on both devices and open Connectors → Oddot Pulse. Check the container and sync a test task. Keep the Mac online for live actions.
