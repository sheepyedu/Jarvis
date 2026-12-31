# 浏览器历史 · MemoraX Work 连接器

[统一接入、后台与迁移](../../docs/JARVIS.md) · [连接指南](../../CONNECTORS.md) · 开发说明

## 用户操作与权限

1. 在内置的 **MemoraX Work 连接器** 下使用「浏览器」，无需为每个浏览器导入连接器。确认这台 Mac 上有目标配置和浏览历史，选择一个或多个配置目录标识。个人、工作和访客配置分开核对，不按昵称合并。
2. 先用MemoraX Work 主程序检查选中的历史库。只需要读取相应的本地历史，例如 Safari 的 `History.db` 和 Chrome 的 `History`。若所选配置均可读，无需额外授权。Safari 等受保护目录被拒绝时，核对路径和应用来源，再决定是否在「系统设置 → 隐私与安全性 → 完全磁盘访问权限」中开启 `~/Applications/MemoraX Work.app`。此权限超出浏览历史范围。也可只保留已能读取的配置。
3. 可选排除网站。填写纯域名，使用 ASCII 或 Punycode，不填完整网址，规则也适用于子域名。首次同步会扫描选定配置当前留存的历史，可能包含从其他设备同步来的访问。确认范围后再绑定。
4. 核对每个配置的最近成功时间与错误。是否加入统一后台刷新由用户另行决定。无需浏览器扩展、Google 或 Apple 登录凭据、验证码、Cookie、API Key 或上传历史库。

缓存包含配置、时间、域名、标题及受限链接，标题可能涉及隐私。不会抓取网页正文，也不能恢复无痕或已清除的历史。访问过页面不代表已读完。

## 首次设置与核验

在 `connectors` 目录使用已安装的环境。首次按[统一接入说明](../../docs/JARVIS.md)确认主应用已安装。以下仅为示例，实际以 `discover` 返回的标识及用户选择为准。

```sh
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli jarvis browser discover
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli jarvis browser probe --profile chrome:Default
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli jarvis browser probe --profile safari:Default
```

`probe` 核对单个库表和总量，不显示标题或网址。`history_unavailable` 也可能表示所选配置已被移除。确认要同时读取这两个配置并排除 example.org 后再执行下例。

```sh
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli jarvis browser bind --include chrome:Default --include safari:Default --exclude example.org
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli jarvis browser sync
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli jarvis browser status
```

每次 `bind` 都替换完整的配置列表和排除列表，必须重传要保留的全部项目。移出配置或新增排除域会立即删除该范围的 MemoraX Work 缓存，原浏览器不受影响。配置目录被其他人复用时应先断开并重新核对身份。最后一条命令只查本地状态，检查各配置的 `last_ok`、`last_attempt` 和 `error`，`scheduled` 表示是否纳入统一计划。用 `jarvis-connect jarvis status` 核对计划是否已加载。

## 停用、迁移与清理

- 关闭「用于 MemoraX Work」只影响桌面使用。要停止采集，按[统一说明](../../docs/JARVIS.md)将「浏览器」移出后台选择。其他来源仍需共用授权时不要撤销整个助手的权限。
从旧版升级时，请按[单应用迁移指南](../../docs/JARVIS.md)验证和切换任务。
- 停止本项后台后，`jarvis-connect browser disconnect` 解绑并保留已缓存历史，`jarvis-connect browser purge --confirm` 另需用户明确确认，会清除此模块的本地缓存。不会删除原始浏览历史、其他连接器快照或已提取的记忆。
