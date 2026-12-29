# Jarvis 1.05（Build 74）· Apple Silicon Mac

[下载 Mac 安装包](https://github.com/sheepyedu/Jarvis/releases/download/v1.05/Jarvis-1.05-74-macOS-arm64.zip) · [SHA-256 校验文件](https://github.com/sheepyedu/Jarvis/releases/download/v1.05/Jarvis-1.05-74-macOS-arm64.zip.sha256) · [项目研究手册](https://github.com/sheepyedu/Jarvis/blob/v1.05/docs/PROJECT_RESEARCH.md) · [实测与复跑](https://github.com/sheepyedu/Jarvis/tree/v1.05/benchmarks/dreaming_eval/r6)

本次仅更新 macOS。打开「记忆 → 项目研究」，选择本地项目，导入已获授权的文件并检查预览。已有 1.04 项目可直接打开，首次写入会升级本地账本。升级前请退出旧版并备份项目目录，避免新旧程序交替写同一库。

## 研究中也能收回外部访问

- 在「更改授权」选「不共享」，旧 MCP 会话下一次读取即被拒绝。正在运行的研究可以继续并私有发布。若要停止模型研究请另点「停止研究」。撤下或替换资料仍会同时中断相关研究、关闭共享，并回滚至该文件首次进入清单之前。
- 默认保持私有。可单独共享当前原文，或共享指定研究发布及其全部原文，含未读部分。添加资料和新增发布不会自动扩大共享范围。重新授权后外部程序需重连。
- 选择「保留两份」会记录取代关系，旧资料标为「历史口径」，让使用者和模型能分清新旧来源。两份资料都可参与研究。替换前请仔细确认受影响的版本与页数。

## 少读重复内容，更快回查依据

- 可勾选重点文件或分段，继续研究时自动带入已读区间与缺口。勾选只改变优先顺序，模型仍可读取整个项目。读取覆盖率不保证模型已核实事实。
- 可开启「核对更正与口径冲突」，追查原披露、修订、期间和合并范围。只读 MCP 支持从更正词回查可能的原文。请展开核对主体、符号、单位和日期，搜索结果不能证明冲突成立或已穷尽全库。
- 数字定位保留符号与常见单位，减少列表序号和角标误报。目录可沿关联页回查。无数字条款会按共有词片段辅助排序，长页仍可用 `next_citation` 继续展开。
- 项目内缓存界面数据和按清单隔离的中文全文索引。预览和原件读取直接打开对应资料。首次建索引仍可能需要等待。

## 模型、隐私与已知边界

默认使用本机 Codex 的 ChatGPT 登录态和 `gpt-6.3-astra` high。主通路每个上下文默认 48 次工具、260,000 个读取字符，以降低自动压缩概率。可改为 medium 或扩大到 355,000 字符，单上下文还可限制为 20 次工具。字符上限和计费 token 不等价。工具自检、登录态就绪与实际额度分开判断。

研究使用隔离动态工具和只读沙箱。个人 MCP 服务逐个关闭，通知脚本与遥测导出禁用，日志与状态库转入临时目录。若检测到自定义端点、外部遥测或无法安全隔离的配置，会拒绝研究并返回 `unsafe_config`。请先检查 Codex 配置与登录状态。临时线程仍可能改变用户目录内缓存或凭据，项目数据库没有额外加密。撤权无法收回已送出、复制、缓存或备份的内容。飞书导出为本地副本，需要单独撤下。

本机登录仍会使用云端推理并消耗对应账号额度。仅导入并发送有权处理的材料。方舟 `deepseek-v4-1-flash-261214` 只在明确选择时使用，需临时输入密钥或配置 `ARK_API_KEY`，仍需本机 Codex 工具运行时。主通路失败不会自动改发备用服务。

## 安装、校验与配套设备

要求 Apple 芯片 Mac 和 macOS 26 或更新版本。把 ZIP 和校验文件放在同一目录，在该目录运行

```sh
shasum -a 256 -c Jarvis-1.05-74-macOS-arm64.zip.sha256
```

预期 SHA-256 为 `297977ede74ac23eb9e8c09b31e37601d965d993c028b01d6bccc93b4612de43`。校验成功后退出旧版，解压并把 Jarvis.app 放入「应用程序」。该包采用本地 ad hoc 签名，未经 Apple 公证。确认来源后按系统提示打开，必要时在「隐私与安全性」检查权限。

[1.03 配套下载](https://github.com/sheepyedu/Jarvis/releases/tag/v1.03) 仍提供其他设备客户端与自托管中继。本次项目研究工作台限 Mac 使用。

- [iPhone](https://github.com/sheepyedu/Jarvis/blob/v1.03/ios/RELEASE-1.03.md) 从 Mac「设置 → 手机端」启用连接，通过一次性配对码核对设备指纹。真机需使用源码与自己的开发团队签名。
- [Apple Watch](https://github.com/sheepyedu/Jarvis/blob/v1.03/watchOS/RELEASE-1.03.md) 使用同一 Apple 账号，开启 iCloud 云盘，在「连接器 → Jarvis Pulse」核对容器，先测试一条待办。
- [自托管 Relay](https://github.com/sheepyedu/Jarvis/blob/v1.03/relay/RELEASE-1.03.md) 需要外网访问时部署自己的 HTTPS 中继，独立配置令牌并保持 Mac 在线。

## English quick start

Verify the ZIP and checksum together with the command above. Quit the previous app, back up your projects, extract Jarvis.app, then move it to Applications. Requires Apple Silicon and macOS 26+. This build uses an ad hoc signature and is not Apple-notarized.

Open **Memory → Project research**. Select files or individual segments to prioritize. The entire project remains in scope. Astra high uses your local Codex sign-in and cloud inference, with 260,000 read characters per context by default. A larger budget, medium effort and a corrections review are optional. Ark requires explicit selection and a separate key.

You can close external MCP access while research continues privately. Use Stop Research to stop the model. Replacing or removing materials revokes access and rolls back affected publications. Inspect original evidence before relying on candidate discrepancies or numeric matches.
