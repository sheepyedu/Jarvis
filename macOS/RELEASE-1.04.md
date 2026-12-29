# Jarvis 1.04（Build 73）· Apple Silicon Mac

[下载 macOS 安装包](https://github.com/sheepyedu/Jarvis/releases/download/v1.04/Jarvis-1.04-73-macOS-arm64.zip) · [SHA-256 校验文件](https://github.com/sheepyedu/Jarvis/releases/download/v1.04/Jarvis-1.04-73-macOS-arm64.zip.sha256) · [项目研究手册](https://github.com/sheepyedu/Jarvis/blob/v1.04/docs/PROJECT_RESEARCH.md) · [实测数据](https://github.com/sheepyedu/Jarvis/tree/v1.04/benchmarks/dreaming_eval/r5)

本次只更新 Mac。打开「记忆 → 项目研究」，创建一个投资项目，导入已获授权的资料，预览送模文本，开始研究。可在后台运行，查看阶段、工具调用次数和耗时，随时停止。旧个人记忆与定时任务保持独立。

## 资料与核验

- 支持文本层 PDF、DOCX、XLSX、CSV、UTF-8 文本、Markdown 和单篇飞书 Docx / Wiki 纯文本导出。缺字页在清单标注。表格保留行列、公式和已存缓存值，不执行公式，缓存可能过期。整份扫描件需要先 OCR。受保护或超限的文件可能被拒收。
- 中文检索兼顾单字、相邻双字和代码。Wiki 显示编号、关联页和原文依据。点击数字可定位到逐字匹配的引用块，未命中的数字会提示核对。数字一致不保证单位、日期或主体一致，覆盖统计仅表示工具返回过的文字范围。
- 重新导入变更资料时可保留两份，或确认影响后替换。替换、撤下都会关闭外部读取，并回滚至该资料首次可见之前，可能连带清除后续研究。不会删除用户的原文件。飞书导出是本地副本，云端权限改变后请同步撤下本地副本。

## 模型与授权开关

- 默认复用本机 Codex 的 ChatGPT 登录态，使用 `gpt-6.3-astra`，默认 high，可选 medium。安装支持隔离动态工具的 Codex 并登录。工具自检与账号就绪分开显示，实际访问还受账号模型权限及额度限制。
- 可手动切换到方舟 `deepseek-v4-1-flash-261214`。需自备密钥，临时输入或通过 `ARK_API_KEY` 注入。此通路仍需 Codex 工具运行时。不会因主通路失败自动发送到备用服务。
- 默认每个上下文最多 48 次工具调用、355,000 个读取字符。单上下文可选 20 次上限。使用本机登录仍需云端推理，项目文本、标题和已有研究可能发送给所选服务，消耗对应账户额度。请先脱敏，确认有权发送。
- MCP 默认关闭。可单独共享当前原文快照，或共享当前研究及该版本全部原文，包括尚未读到的部分。后续导入、研究不会自动扩大授权。重新授权后需重连。撤权会阻止旧会话继续查询，不能收回已经发送、缓存或备份的资料。本地库依赖 macOS 用户文件权限，不额外加密。

## 安装与校验

适用于 Apple 芯片 Mac，macOS 26 或更新版本。两个文件放入同一目录，在该目录运行

```sh
shasum -a 256 -c Jarvis-1.04-73-macOS-arm64.zip.sha256
```

预期 SHA-256 为 `5b0f51588f4ac70cc600315d696ea3de0c68fab53a79ea1ab5eae6469c58fa68`。核对成功后，等待现有任务完成并退出旧版。解压并把 Jarvis.app 移至「应用程序」。本包采用本地 ad hoc 签名，未经 Apple 公证。确认来源可信后按系统提示打开，必要时在「隐私与安全性」重新授予权限。无需清除旧资料。

## 其他设备

[1.03 配套下载](https://github.com/sheepyedu/Jarvis/releases/tag/v1.03) 保留以下客户端及中继包。项目研究工作台目前仅在 Mac 上提供。

- [iPhone](https://github.com/sheepyedu/Jarvis/blob/v1.03/ios/RELEASE-1.03.md) 在 Mac「设置 → 手机端」启用连接，生成一次性配对码，用手机扫码核对设备指纹。模拟器包不能装在真机上，真机请使用源码和自己的开发团队签名。
- [Apple Watch](https://github.com/sheepyedu/Jarvis/blob/v1.03/watchOS/RELEASE-1.03.md) 在 Mac 与 Watch 使用同一 Apple 账号和 iCloud 云盘，打开「连接器 → Jarvis Pulse」并核对容器，先测试一条待办。
- [自托管 Relay](https://github.com/sheepyedu/Jarvis/blob/v1.03/relay/RELEASE-1.03.md) 需要手机外网访问时，按说明部署自己的 HTTPS 中继，单独配置令牌，保持 Mac 在线。

## English quick start

Download the Mac ZIP and checksum above. Verify both in the same directory with the command shown, quit Jarvis, extract and move Jarvis.app to Applications. Apple Silicon and macOS 26+ are required. The build is ad hoc signed and not Apple-notarized.

Open **Memory → Project research**. Preview authorized documents before starting. Codex uses your ChatGPT account with Astra 6.3 high by default. Medium effort and a smaller single-context tool budget are optional. Ark is an explicit alternative requiring your key. Both routes use cloud inference and the local Codex tool runtime. Account usage and data terms apply.

Use the numbered sources and literal number matches to verify claims. Read-only MCP is private by default. Choose a frozen originals-only or publication-plus-sources snapshot. Replacing or removing a source revokes sharing and rolls back dependent release history. Already delivered data cannot be recalled. Remove downloaded Feishu copies separately when cloud access changes. Companion apps and Relay remain available from the linked 1.03 release.
