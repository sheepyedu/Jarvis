# Jarvis 1.08（Build 77）· Apple Silicon Mac

[下载 Jarvis 1.08](https://github.com/sheepyedu/Jarvis/releases/download/v1.08/Jarvis-1.08-77-macOS-arm64.zip) · [SHA-256 校验文件](https://github.com/sheepyedu/Jarvis/releases/download/v1.08/Jarvis-1.08-77-macOS-arm64.zip.sha256)

本次只更新 macOS。打开**「记忆 → 总览 → 体验测试库」**，无需连接账号即可用一套虚构资料试用项目编辑、待办联动和原文回查。本版还修复了项目变更记录、自动待办关联、混合资料批量提炼和关键事件标签四处问题。

## 安装与升级

需要 Apple 芯片 Mac 和 macOS 26 或更新版本。下载 ZIP 和校验文件，放在同一目录，在该目录运行以下命令。看到 `OK` 后再解压。

```sh
shasum -a 256 -c Jarvis-1.08-77-macOS-arm64.zip.sha256
```

- 安装包 `Jarvis-1.08-77-macOS-arm64.zip` 大小为 42,535,860 字节（40.57 MiB）。
- SHA-256 为 `3439ea166108c54be664f72b6ec19f110df9bce4454a43c18e52ae7b17a98963`。
- 本版通过 GitHub Release 手动分发，使用 **ad hoc 临时签名，未经 Apple 公证**。请核对下载来源和校验和，按 macOS 提示操作。
- 升级前请退出旧版并备份本机 Jarvis 数据，再将解压得到的 `Jarvis.app` 放入「应用程序」。避免新旧版本同时写入同一资料库。

## 体验测试库

测试库按需加载，每次打开都创建独立的临时副本。正式库已有数据也可以使用。先选一个项目，编辑「产品技术」并保存，展开变更记录查看前后值。再从「来源与依据」打开原文，完成一条关联待办，或到「资料」撤下原件，观察关联卡片如何变化。

| 内容 | 规模 |
| --- | --- |
| 记忆 | 123 条，含 14 个项目、38 个人物、27 条关联任务、30 条知识和 14 条生活记录 |
| 项目 | 覆盖九个投资阶段，另有未分类项目，可试用分类规则 |
| 原件 | 274 份，含 236 份 Markdown、12 份 TXT、8 封 EML、5 份 HTML、4 份 CSV、3 份 DOCX、2 份 PDF，以及 XLSX、TSV、JSON、RTF 各 1 份 |
| 体积 | 记忆与资料正文约 1.08 MB，全部内置测试资源共 1,252,122 字节 |

**「重置测试库」** 会丢弃本次修改并重新载入样例。**「清空并退出」** 会删除临时副本，回到原来的记忆库。测试库的编辑和待办不会写入正式库。资料检查、整理及回查都在本机进行，不会连接外部账号或向模型发送内容。

## 四项修复

- **J45 · 项目变更记录**　仅修改产品技术时，项目历史和总览的待整理详情都会显示该字段的旧值和新值。综述、背景、市场竞争和关注问题也按实际变动记录。
- **J62 · 自动待办关联**　同一轮整理新建的待办可以关联到所属项目。优先采用明确的项目关系。关系缺失时，只有标题完整、唯一命中本轮处理的活跃项目才会补充关联。重名或同时提到多个项目时不自动猜测。
- **J05 · 批量提炼**　确认发送前先在本机检查文件。空白或无可提取正文的文件保留本机副本并提示跳过，其余可读文件进入确认清单。若全部没有正文，就不发起发送。提炼报错会显示「提炼失败」。
- **J52 · 关键事件标签**　未判定属性的本机摘要不再默认显示「事实」。只有用户或模型已明确标注时才显示相应标签，不根据「预计」等措辞自动判断。

## 验证与已知边界

- 应用与 ZIP 均通过分发检查，解压后复核了代码签名、运行依赖、MCP 通信及测试库文件。21 条引文和行号经逐字核对。资料中保留了一份 6 字节的空白 TXT，用于复测跳过行为。
- 正式库仍须逐次确认发送。若副本损坏、版本变化或授权失效，整理可能中止，请重新核对清单。已确认的文件不会在发送时被静默删减。
- 没有文字层或禁止复制的 PDF 可能无法提取正文。当前不提供 OCR，不执行工作簿宏或重新计算公式。撤下正式库资料会清理受管副本和相关派生内容，请先核对影响范围。

[iPhone、Apple Watch 和自托管中继](https://github.com/sheepyedu/Jarvis/releases/tag/v1.03) 沿用现有配套下载。

## English quick start

Requires an Apple Silicon Mac running macOS 26 or later. Verify the ZIP with the command above, quit Jarvis, back up your data and move the extracted app to Applications. This is a manual download with an ad hoc signature and no Apple notarization.

Open **Memory → Overview → Try demo** to explore 123 fictional records and 274 files in 11 formats. The demo stays offline in a separate temporary library. **Reset demo** reloads its original contents. **Clear and exit** discards your changes and returns to your regular library.

Project history now shows the fields that changed. Newly generated to-dos can appear under their projects. Blank documents are flagged and skipped before you approve a batch. Key events without an explicit classification no longer default to Fact.
