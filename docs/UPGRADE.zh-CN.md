# 奇异点 Oddot 1.03（73）升级清单

## 每台 Mac 首次升级

1. **先退出，再备份。** 保存未发草稿，等 Work、录音、整理和手机同步结束。暂停旧版定时同步并退出应用。在访达按 ⇧⌘G 前往 `~/Library/Application Support/`，备份以旧版英文名命名的整个文件夹。暂时保留旧应用和原目录。
2. **手动安装新包。** 核对发布方提供的校验值，把 `Oddot.app` 放入应用程序目录并启动。首次启动会在同一台 Mac、同一系统账户下自动复制旧资料。目标为 `~/Library/Application Support/Oddot/`。复制期间请保持旧版关闭。发现两套已有资料时不会自动合并或覆盖。
3. **核对后再启用同步。** 抽查人物和项目关联、私密与冻结记忆、聊天、待办、复盘，以及 Work 历史里的文件夹和派发结果。从历史列表重新打开已保存的会话。本机持有的协作板、修订与附件引用按所有者恢复，需重新邀请成员。偏好和侧边栏采用新版默认值。草稿、运行中的进程和旧授权不会接续。请重新确认 Dreaming 范围，按需启用连接器、手表同步、定时任务与远程连接。
4. **按需重新授权。** 检查麦克风、日历、提醒事项、自动化、辅助功能、完全磁盘访问与文件目录授权。重新绑定连接器、钥匙串凭据、隐私过滤器及外部工具。CLI 使用 `oddot-connect`，MCP 工具使用 `oddot_*`。如使用天气快捷指令，名称改为 `Oddot Weather`。避免新旧后台任务同时运行。
5. **检查工作区和录音。** 若新版目录有 `Workspace-links-skipped.json`，按清单核对外部链接并在新位置重建虚拟环境。Just Press Record 和手表在 Mac 上已归档的原件、逐字稿与时间信息会一起迁入。重新授权后再继续转写，旧版未提交的记忆写入不会自动执行。

**回退**　迁移失败时原资料保持不变。若需回退，先退出新版，另存新版目录，再使用原应用和原目录。两边后续编辑不会自动互相合并。请勿把个人资料、密钥或令牌放进仓库或发布包。

## 发布者与设备配置

- **Mac**　新标识为 `local.oddot.desktop`。本机构建采用临时签名。对外分发时由发布者统一使用 Developer ID 签名并公证，安装者无需自行签名。发布前核对 `codesign --verify --deep --strict Oddot.app`。
- **iPhone**　在 Xcode 配置主应用和通知扩展的团队、唯一 Bundle ID、共享 App Group 和推送权限。中继的 APNs 主题要与主应用一致。Mac 的「使用沙盒环境」是全局开关，开发签名开启，生产签名关闭，同一配置不能混用两种环境。更新 Mac、手机和中继后重新扫码配对。旧密钥和离线待发操作不会移入新配对。[手机说明](../ios/RELEASE-1.03.md)
- **Apple Watch**　配置手表和小组件的签名、iCloud 容器及权限，并在 Mac 选择同一容器。先等旧录音和待办同步完成，保留旧 iCloud 目录及尚未同步的设备数据。新容器不会自动接管旧云端文件。[手表说明](../watchOS/RELEASE-1.03.md)
- **服务器**　部署匹配版本的[中继](../relay/RELEASE-1.03.md)和[连接器目录](../macOS/Tools/Exchange/README.md)。目录地址为 `https://syhy.work/oddot-connectors/`，定义格式为 `oddot.connector.v1`。完整 ZIP 工具包由维护者单独提供。
- **应用内更新**　保留了原发布者的验证公钥。发布机需将对应私钥安全配置在 `~/Library/Application Support/Oddot-Publisher/ed25519-private.key`（目录权限 700，文件权限 600）。在仓库根目录运行 `bash macOS/Tools/publish-update.sh publish /绝对路径/Oddot.app`，把生成的 `manifest.json` 和 `Oddot-73.zip` 一起部署到 `https://syhy.work/oddot/stable/`。请勿直接改名复用旧安装包或更新清单。更换任一公钥后须重新构建客户端。
