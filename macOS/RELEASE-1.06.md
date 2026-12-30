# Jarvis 1.06（Build 75）· Apple Silicon Mac

[下载 Jarvis 1.06](https://github.com/sheepyedu/Jarvis/releases/download/v1.06/Jarvis-1.06-75-macOS-arm64.zip) · [SHA-256 校验文件](https://github.com/sheepyedu/Jarvis/releases/download/v1.06/Jarvis-1.06-75-macOS-arm64.zip.sha256) · [项目研究手册](https://github.com/sheepyedu/Jarvis/blob/v1.06/docs/PROJECT_RESEARCH.md) · [四轮实验与逐题结果](https://github.com/sheepyedu/Jarvis/tree/v1.06/benchmarks/bitter_race)

本次只更新 macOS。「记忆 → 项目研究」现在由 **DreamLite R3.1** 驱动。你可以继续用本机 Codex 的 ChatGPT 登录态，也可以直接选择方舟，无需为了使用方舟安装 Codex。两条通路都使用云端推理。请先检查预览，只导入有权发送的资料。

## 安装与升级

需要 Apple 芯片 Mac 和 macOS 26 或更新版本。把 ZIP 和校验文件保存到同一目录，运行

```sh
shasum -a 256 -c Jarvis-1.06-75-macOS-arm64.zip.sha256
```

ZIP 的 SHA-256 为 `b86e58302f21be08c077516f78edbba6ed63a005be9316b25ae1fb55670c8048`。

退出旧版，备份 `~/Library/Application Support/Jarvis/Research` 后解压，将 Jarvis.app 放入「应用程序」。1.04 和 1.05 的项目可以继续打开，原件副本、旧页面与证据编号沿用原账本。首次写入时会按需升级旧授权字段。请勿让新旧程序同时写一个库。

本包使用本地 **ad hoc 签名，未经 Apple 公证**。请确认下载来源与校验和，再按系统提示操作。签名校验可检查包完整性，不能证明开发者身份。

## 研究有什么变化

- **按证据分批写入。** 本地扫描文本，生成多处预览。模型先选材，再独立精读，每条记忆关联可核对的原文片段。短材料能放进一批时直接精读。新证据到达时会核对可能被取代的旧口径。
- **选择重点。** 可以指定文件或分段，勾选「核对更正与口径冲突」。重点只影响顺序，整库仍在本次授权范围内。两条通路每轮预算为 355,000 个发送字符、最多 48 次模型请求，可选 20 次。发布可能仅覆盖部分材料，请检查阅读范围和原文。
- **11 种文件。** 支持 TXT、MD、CSV、PDF、DOCX、XLSX、HTML、EML、JSON、JSONL、PNG。Word 保留增删痕迹，Excel 展示多表、单元格、公式和已有缓存值，不重算。扫描 PDF 的无文字页及 PNG 显示 `[UNPARSED_VISUAL_PAGES]`。未提供 OCR 或图像理解，请自行核对原件。
- **继续回查。** 点击页面下方的依据可查看对应原文块。共享含有 DreamLite 记忆的发布时，外部程序还能通过只读 MCP 的 `context` 和 `pull` 查看记忆和拉取原文。原有五个只读工具仍可用。

## 选择服务与管理授权

默认模型为 `gpt-6.3-astra`。规划和写入采用 medium，跨次核对采用 high。使用隔离临时线程，关闭个人 MCP、外壳、外部搜索和遥测导出，核对账号与工作区。自定义端点或无法隔离的配置可能阻止运行。

显式选择方舟后，通过原生 HTTPX 调用 `deepseek-v4-1-flash-261214`。默认开启思考，强度 high，可在界面关闭。密钥只从运行时 `ARK_API_KEY` 或界面临时输入读取，不写入项目、配置或命令行参数。主通路出错不会自动改发方舟。两个服务各自计费。

共享默认关闭，支持只共享当前原文或共享指定发布及其全部原文，包括未读部分。新增资料不会自动扩大授权。关闭共享会使旧会话失效，研究仍可私有完成。要中止模型调用请点「停止研究」。

撤下或替换原件会关闭共享、阻止旧研究提交，并清除本地受影响的记录、历史和索引。独立批次可以在本地恢复，受牵连的其他来源在下次确认研究后优先重整。项目库没有另加密。撤权无法撤回已经发出、复制、缓存或备份的内容。

## 实验结果和限制

[终局报告](https://github.com/sheepyedu/Jarvis/blob/v1.06/benchmarks/bitter_race/ROUND_03_REPORT.md) 记录了四轮演进。R0 暴露大库超时与旧记忆残留，R1 采用独立证据批次，R2 引入局部统计与追查，R3 去掉全稿复核并改善表格选材。三路评审最终签认了 R3.1 的授权修复。

- 五档首跑共 55 个目标，Astra 和方舟开思考都写中 55 个，关思考写中 53 个。2,476 份全库的三次方舟开思考写入均为 11/11，其中两个目标每次都靠追查找回。固定同一批证据互换思考设置，66 个针位没有翻转。思考的收益主要见于选材和查证，未证明对同一份证据普遍更准。
- 题目在开发期间重复使用，问答仅首跑，额外重复主要测写入。510 份答卷中，关思考的 DS 裁判标出 0 次致命错误，Astra 裁判标出 21 次。Astra 与主通路同族。五档中方舟开思考的在线回查仍有两道致命错误，高难卷的纯记忆回答中两种模型都出过错。
- 文风明显变化的长文插入更容易发现。同文风且没有可用线索时，纯记忆表现接近盲读。撤掉一份来源也可能影响同批其他记忆，在旧库回放中，涉及依赖的来源平均连带损失约 8%，最高约 45%。请核对原文，尤其是数字、单位、修订方向和最终决定。
- 上述问答来自 `27d294d`，授权热修为 `12af273`。桌面增加了账本兼容、重点选择与授权检查，并将方舟规划强度调至 high。实验分数不代表任意新项目的准确率。

本次使用解压后的签名应用和合成资料实测默认 Codex、方舟开思考及关思考三种配置，覆盖多格式预览、真实研究发布、依据回查、只读 stdio MCP、关闭共享和撤源后的本地字节检查。

[iPhone、Apple Watch 与自托管中继](https://github.com/sheepyedu/Jarvis/releases/tag/v1.03) 沿用 1.03 配套下载。

## English quick start

Requires an Apple Silicon Mac with macOS 26 or later. Verify the ZIP using the command above. Quit Jarvis, back up your Research directory and move the extracted Jarvis.app to Applications. This is an ad hoc signed build without Apple notarization.

Open **Memory → Project research**. Preview the files, select a provider and confirm the upload. Astra uses your local Codex sign-in. Ark works directly with a temporary key and defaults to high-effort thinking. Both use cloud inference. No automatic provider switch occurs. Image-only pages are marked for manual review.

MCP sharing is opt-in. Closing access invalidates old sessions. Removing a source also interrupts affected work and clears dependent records. Independent batches can be restored locally. Reprocessing waits for a new confirmation. Always verify important claims against the original evidence.
