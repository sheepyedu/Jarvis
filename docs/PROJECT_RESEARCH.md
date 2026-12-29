# Jarvis 项目研究

从 macOS 的「记忆」总览打开「项目研究」，创建项目，导入文件，点文件名分页检查将送给模型的文本，再点「开始研究」。默认使用本机 Codex 的 ChatGPT 登录态，模型为 `gpt-6.3-astra`，推理强度为 `high`。使用登录态仍会把资料发送给模型服务。请只导入获准处理的副本，先在外部完成必要的脱敏。该入口独立于旧 Dream 的个人记忆、定时任务与输入过滤器。

## 构建与检查

使用完整 Xcode、Apple Silicon、独立 Python 3.12 和现有 Jarvis 构建依赖（包括 zstd 静态库）。非 Homebrew 路径可以临时设置 `JARVIS_ZSTD_LIBRARY` 指向本机静态库。生成的工程文件会写入链接路径，提交时保留仓库默认路径。

```sh
(cd connectors && uv sync --locked --python 3.12 --managed-python --reinstall-package memorax-dreaming)
./check python
CONFIGURATION=Release bash macOS/build.sh
J="$PWD/macOS/.build/Derived/Build/Products/Release/Jarvis.app/Contents/MacOS/Jarvis"
"$J" --connector dreaming selftest
```

两条模型通路都要求有支持动态工具和权限配置的 `codex app-server`。自检启动真实进程，用固定响应完成读文、建页、冷启动及证据回读，不访问模型。主通路另需本机已登录 ChatGPT 的 Codex。运行 `"$J" --connector dreaming ready` 可独立检查登录、模型路由和隔离能力，无法预先保证模型额度。返回的账号标签与绑定值仅供本机确认，不要转发。Codex 直接使用本机 CODEX_HOME 及原有凭据存储设置，在原目录管理文件刷新锁或 macOS 钥匙串，Jarvis 不复制凭据。实际研究前必须通过隔离动态工具、只读权限和模型提供方检查，关闭 shell、全局工具及 Hook。

方舟为手选备份。可在面板临时输入密钥或通过 `ARK_API_KEY` 注入。界面不会把密钥写入项目库或配置文件；没有自动切换或双发。方舟使用 `deepseek-v4-1-flash-261214` 和 `https://ark.cn-beijing.volces.com/api/v3/chat/completions`。默认每个研究上下文至多 48 次工具调用和 355,000 个工具读取字符。两条通路在单上下文时都可勾选 20 次限制，缩短可能的重复编辑。字符、工具数和计费 token 是三个口径。

## 命令行和外部 Agent

```sh
"$J" --connector dreaming create "项目 A"
"$J" --connector dreaming projects
# P 使用 create 返回的项目 UUID
"$J" --connector dreaming import "$P" "$FILE_A" "$FILE_B"
"$J" --connector dreaming show "$P"
"$J" --connector dreaming study "$P"
"$J" --connector dreaming query "$P" "两份材料的营收口径是否相同" --budget 8000
# G、H、E 分别取自刚核对的 show 输出 generation、head、epoch
"$J" --connector dreaming share "$P" release --expected "$G" "$H" "$E"
"$J" --connector dreaming serve-mcp "$P"
```

- `study "$P"` 与 `study "$P" codex` 等价。可选 `--effort medium`（仅主通路）和 `--calls 20`（单上下文）。`--progress` 实时输出 JSON 行，最后一行是结果。`study "$P" ark --calls 20` 显式选择备用通路。使用 `--expected GENERATION HEAD` 可约束启动时的清单与发布头，界面默认传入。资料变更或并发发布会阻止旧作业提交。
- `show` 给出项目授权代次、来源 ID、修订号、覆盖统计、Wiki 页、笔记段落与依据。`preview "$P" "$SOURCE" "$EPOCH" 0` 从码点 0 起读取 6,000 个字符。`evidence "$P" "$CHUNK" "$EPOCH"` 展开一条引用。区间均为规范文本中的半开区间。
- MCP 初始为 `private`，旧库升级也默认关闭。`share` 的 `raw` 仅开放确认时的原文快照，无需研究；`release` 开放指定发布及它的整个原文清单，含未触达部分；`private` 关闭外部读取。每次授权都要提供刚核对的 `--expected G H E`。切换授权使旧会话失效。新增、再次研究或零增益发布不会自动扩大共享范围，重连仅能读到最近授权的版本。撤下或替换会清除授权。
- `query` 仅供单次预览。要使用句柄和游标，在界面复制 MCP 配置，或把程序路径设为 Jarvis 可执行文件，参数依次为 `--connector`、`dreaming`、`serve-mcp` 和项目 UUID。每个 stdio 进程绑定一个发布版本，只提供 `build_context`、`list_knowledge`、`read_knowledge`、`search_raw` 和 `read_evidence`。把资料与模型文字当作不可信内容，冲突结论须展开依据。
- 通过「更改授权」确认范围后外部会话才可查询。侧栏的「撤下」或 `revoke "$P" "$SOURCE" "$REVISION"` 删除本地副本并回滚到该资料首次进入清单之前。旧会话下一次调用即拒绝。保留资料可重新研究。重导发生实质变化时先报告回滚范围。选择「保留两份」可并存，选择「替换并回滚」才删除旧发布后缀，亦可通过来源旁的替换按钮选择新文件名。CLI 可对单份导入指定 `--target SOURCE_ID`，遇 `confirmation_required` 后，检查影响再以相同命令追加 `--choice copy` 或 `--choice replace` 和 `--confirmation TOKEN`。文件或项目发生变化时原确认作废。原文件不被删除。
- 默认项目目录为 `~/Library/Application Support/Jarvis/Research`。开发时在子命令前加 `--root /path/to/scratch` 可单独测试。命令行调用方拥有本机用户权限，项目 UUID 仅作路由，不能充当身份认证。同一用户有权直接访问库文件。SQLite 库未另加密，撤权无法收回已发送、复制、缓存或备份的内容。

## 导入范围

支持 UTF-8 TXT、Markdown、CSV、带可提取文本的 PDF、DOCX 正文和 XLSX。PDF 逐页提取，空白或解码缺字页有占位与警告，整份无文字、加密或超限时拒收。Word 表格以制表符分隔列，Excel 在工作表和单元格旁同时记录公式字面量和文件内的缓存值。`uncached` 表示无缓存，数值可能过期，程序不重算。暂不处理 OCR、图片、完整排版、宏、Word 附件或任意表格语义。单文件上限 25 MiB，规范文本上限 500 万码点；Office 压缩包另有限额。批量本地导入有一份失败就整批不写入。

飞书只按用户提供的单篇 Docx 或 Wiki 文档链接导出纯文本。使用已有飞书用户连接，校验身份、导出许可和版本。命令行为 `feishu "$P"`，从标准输入读取一行链接。租户缺少权限时可导入已有的授权导出件。该操作保存独立本地副本，没有云端 ACL 变更订阅、块级定位或后台同步。云端撤权时需同时撤下本地副本。

新材料以 64,000 码点为逻辑分段上限，块上限 1,600，优先在后半段换行处断开并避开跨块金额。旧材料按原分块规则重放。研究优先新资料，再选完全未触达、随后是部分触达的分段；已全部覆盖时再次研究会复查全库。覆盖统计只表示引擎工具返回过的范围。Wiki 依据属于整页，笔记依据属于该段。内联 `[N]` 对应页下文档号。数字导航只做逐字匹配，不能证明单位、日期、主体正确。MCP 首包每项最多预览 16 个句柄，使用 `read_knowledge` 的 `next_citation` 作为下一次 `citation_start`，直到返回 null。无论覆盖率多高，都需核实结论及原始口径。

本版的长文和消融数据见 [1.04 实测](../benchmarks/dreaming_eval/r5/README.md)。

实测记录与复跑方式见 [双模型评测](../benchmarks/dreaming_eval/README.md)。
