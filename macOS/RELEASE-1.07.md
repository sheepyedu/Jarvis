# Jarvis 1.07（Build 76）· Apple Silicon Mac

[下载 Jarvis 1.07](https://github.com/sheepyedu/Jarvis/releases/download/v1.07/Jarvis-1.07-76-macOS-arm64.zip) · [SHA-256 校验文件](https://github.com/sheepyedu/Jarvis/releases/download/v1.07/Jarvis-1.07-76-macOS-arm64.zip.sha256) · [记忆界面与验证记录](https://github.com/sheepyedu/Jarvis/blob/v1.07/docs/SWIFT_V4_MERGE.md) · [2,476 份原件全量报告](https://github.com/sheepyedu/Jarvis/blob/v1.07/docs/SWIFT_V4_POOL_REPORT.md)

本次只更新 macOS。在「记忆」中可以查看项目、人物、待办和知识的关联，按自己的分类规则整理卡片，也可以从首页回查获准资料的原文。**只有本地编辑时，整理在 Mac 上完成。** 出现新的已授权来源事件时，Dreaming 继续使用模型。导入的资料需要单独确认发送。

## 安装与升级

需要 Apple 芯片 Mac 和 macOS 26 或更新版本。下载 ZIP 和校验文件，放在同一目录，在该目录运行以下命令。看到 `OK` 后再解压。

```sh
shasum -a 256 -c Jarvis-1.07-76-macOS-arm64.zip.sha256
```

- 文件名为 `Jarvis-1.07-76-macOS-arm64.zip`，大小为 41,683,255 字节（39.75 MiB）。
- SHA-256 为 `22701dffb0da5ffd392c6e23817d193e0b626f5e43dd4b9c4959283a206d0e01`。
- 退出旧版并备份本机 Jarvis 数据，再把解压得到的 Jarvis.app 放入「应用程序」。请勿让不同版本同时写入同一个资料库。此包使用 **ad hoc 临时签名，未经 Apple 公证**。请核对下载来源与校验和，按 macOS 提示操作。
- 从 1.06 升级时请留意，桌面记忆已统一使用 Swift V4 与 Flow 导入、推理通路。旧「项目研究」宿主、方舟直连与研究共享接口已退役。旧研究文件不会自动迁移或获得新授权。如需继续使用原件，在「记忆 → 资料」中重新选择。后台任务可从首页发起。

## 记忆与本地整理

- **总览与详情**　顶部保留记忆对话，时间线展示最近十条跨日记忆。七日统计支持悬停查看。重点待办可打开桌面待办列表或记忆任务详情，「查看全部」进入记忆的待办任务页。项目抽屉保留九个投资阶段、含「遇阻」的五个状态，以及产品技术、市场竞争等字段。
- **分类与关联**　自定义项目分类可以改名和编辑匹配关键词。人物与知识可按关联项目筛选。知识、任务详情可以添加已有卡片，或新建并关联。普通记忆删除后先移入归档库，可恢复或再次确认彻底删除。
- **整理设置**　未完成连接器首次授权也能整理本地变更。自动到期或确认「立即整理」时，仅有本地编辑就按规则匹配未锁定的项目，冲突时保留原状。手动整理后显示处理和归类数量。选择「仅手动整理」可关闭自动整理。
- **本机摘要**　今日或行业综述还没有模型结果时，从可见卡片动态摘录。归档、撤下后按当前内容重算，不写入后台模型综述缓存。

## 资料、授权与回查

本地文本提取覆盖 **19 种扩展名**。包括 TXT、MD、Markdown、CSV、TSV、JSON、JSONL、XML、YAML、YML、LOG、HTML、HTM、RTF、DOCX、PPTX、XLSX、PDF 和 EML。

- 先在本机解码邮件正文并逐行脱敏，跳过邮件头与附件。Excel 工作簿中的图表专页不再阻断其他数据表的读取。HTML 可从截断标签中恢复仍能解析的正文。修复 PDF 空字符导致整份文档无法提取的问题。
- 本地文件与飞书导出件可按文件名、来源、格式筛选。只有确认的版本才可在本轮发送给模型。首页开启完整访问后可用 `evidence_search` 回查该轮实际读过的版本。重要结论请核对原文、日期和版本。
- **「撤下资料」会直接清理本机受管副本和受影响的派生内容**，包括已归档的来源卡、相关待办与绑定的首页对话。缺少完整来源链的摘要、简报和撤销记录也可能被清除。其他受影响资料需重新确认才能整理。撤下不能收回已发出的请求，也不会删除外部原件、云端文件、备份或其他设备的副本。

## 验证结果与已知边界

- 离线导入 2,476 份真实原件，2,455 份可提取文本全部通过中段窗口逐字节回读。其余为 14 张 PNG、4 份无文字层 PDF、3 份禁止复制的 PDF。全量过程没有向模型发送这些原件。
- 773,645 个分段共用一个索引。逐份用正文片段回查，目标来源首位命中 2,121/2,455（86.4%），前五命中 2,365/2,455（96.3%），前五且分段覆盖原文中点 2,275/2,455（92.7%）。这些数字衡量片段检索，不能推算模型答题准确率。首次全库建索引仍需时间。
- 不提供 OCR 或图表视觉理解，不运行宏或公式。EML 单封上限 16 MiB，仅提取受支持的正文。跨语言检索短终稿时仍可能先出现旧稿。11 组冻结回放与 528 份合成资料的命中计数保持稳定。
- 通过 28 组本机门禁、73 个沙箱单测及两轮严格端到端验证，共 818 项断言。发行包另经 ZIP 完整性、签名、运行依赖、隔离钥匙串、MCP 和生产构建边界检查。

[iPhone、Apple Watch 与自托管中继](https://github.com/sheepyedu/Jarvis/releases/tag/v1.03) 沿用 1.03 配套下载。

## English quick start

Requires an Apple Silicon Mac running macOS 26 or later. Verify the ZIP with the command above. Quit Jarvis, back up your data and move the extracted Jarvis.app to Applications. This build is ad hoc signed and has no Apple notarization.

Open **Memory** to manage linked cards, edit project rules and choose manual or scheduled organizing. Local edits alone use on-device rules. New authorized connector events can use a model. In **Memory → Materials**, review the exact file versions before approving a model run. Legacy research files and permissions do not migrate automatically.

Deleting a memory moves it to Archive. Removing a material clears the managed local copy and dependent records, including archived cards. Reprocessing needs fresh approval. Image-only pages have no OCR. Check dates and original passages when versions disagree.
