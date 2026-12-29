# Jarvis 项目研究

从 macOS 的「记忆」总览打开「项目研究」，创建项目，导入文件，点文件名分页检查将送给模型的文本，再点「开始研究」。默认使用本机 Codex 的 ChatGPT 登录态，模型为 `gpt-6.3-astra`，推理强度为 `high`。使用登录态仍会把资料发送给模型服务。请只导入获准处理的副本，先在外部完成必要的脱敏。该入口独立于旧 Dream 的个人记忆、定时任务与输入过滤器。

## 1.05（Build 74）研究选项

勾选文件或展开「按分段选择」指定重点。未勾选时自动优先新资料和阅读缺口。**重点影响研究顺序，整库资料仍在授权范围内**。再次研究自动附带已读和缺口的半开区间，目标分段优先。单段至多列 50 个已读和 50 个未读区间，总长度受限，省略处有提示。历史阅读不授予本轮引用权。

默认 Astra high 每个上下文最多 48 次工具、260,000 个读取字符。可选扩大到 355,000。默认档降低压缩概率，语言、表格和生成长度仍会影响结果。压缩后尤其要展开原件，复核金额、日期、单位和主体。项目记录工具返回区间、写入页号、版本和压缩次数，不表明模型已理解或再次核验了所有事实。

「核对更正与口径冲突」会要求辨别主体、期间、单位与合并范围，并在依据足够时维护“口径冲突与更正”页。无主体的全局问题可先用 `search_raw(query="数字冲突",limit=4)`，逐一 `read_evidence` 核对，再查 `list_knowledge(query="",limit=20)` 和相关页。更正词分别检索，按年、科目前缀相似性追查旧披露，还会扫描前 512 块的同式金额。候选可能包含单方材料和近似主体，不能据此认定冲突或穷尽全库。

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

登录前读取个人配置，并验证实际生效的配置。自定义 OpenAI 或 ChatGPT 地址、外部遥测导出、活动配置档等不兼容设置会被拒绝（`unsafe_config`）。不修改个人配置。逐个禁用个人 MCP，清空 notify，关闭 OTEL 导出，禁存历史，日志和 SQLite 状态指向短生命周期的工作目录。Codex 仍管理原目录里的凭据、锁和缓存。ephemeral 无法保证用户目录零写入。元数据实测记录了观察窗口内其他会话和缓存的变化，无法按进程归因。撤下资料无法清除第三方工具日志或收回已发送内容。

方舟为手选备份。可在面板临时输入密钥或通过 `ARK_API_KEY` 注入。界面不会把密钥写入项目库或配置文件；没有自动切换或双发。方舟使用 `deepseek-v4-1-flash-261214` 和 `https://ark.cn-beijing.volces.com/api/v3/chat/completions`。方舟每个上下文默认至多 48 次工具和 355,000 个读取字符。两条通路在单上下文时都可勾选 20 次限制，缩短可能的重复编辑。字符、工具数和计费 token 是三个口径。

## 命令行和外部 Agent

```sh
"$J" --connector dreaming create "项目 A"
"$J" --connector dreaming projects
# P 使用 create 返回的项目 UUID
"$J" --connector dreaming import "$P" "$FILE_A" "$FILE_B"
"$J" --connector dreaming show "$P"
"$J" --connector dreaming study "$P"
"$J" --connector dreaming query "$P" "两份材料的营收口径是否相同" --budget 8000
# G、H、E 分别取自刚核对的 show 输出 generation、head、share_epoch
"$J" --connector dreaming share "$P" release --expected "$G" "$H" "$E"
"$J" --connector dreaming serve-mcp "$P"
```

- `study "$P"` 与 `study "$P" codex` 等价。可选 `--effort medium`（仅主通路）和 `--calls 20`（单上下文）。`--progress` 实时输出 JSON 行，最后一行是结果。`study "$P" ark --calls 20` 显式选择备用通路。使用 `--expected GENERATION HEAD` 可约束启动时的清单与发布头，界面默认传入。资料变更或并发发布会阻止旧作业提交。
- `study "$P" --focus "$SEGMENT_ID" --conflicts` 指定重点并核查更正，分段 ID 取自 `show` 的 `sources[].segments[].id`，可空格分隔多个 ID。`--expanded` 使主通路读取上限增至 355,000。两种选项可独立启用。
- `show` 给出项目授权代次、来源 ID、修订号、覆盖统计、Wiki 页、笔记段落与依据。`preview "$P" "$SOURCE" "$EPOCH" 0` 从码点 0 起读取 6,000 个字符。`evidence "$P" "$CHUNK" "$EPOCH"` 展开一条引用。区间均为规范文本中的半开区间。
- MCP 初始为 `private`，旧库升级也默认关闭。`share` 的 `raw` 仅开放确认时的原文快照，无需研究；`release` 开放指定发布及它的整个原文清单，含未触达部分；`private` 关闭外部读取。每次授权都要提供刚核对的 `--expected G H E`。切换授权使旧会话失效。新增、再次研究或零增益发布不会自动扩大共享范围，重连仅能读到最近授权的版本。撤下或替换会清除授权。研究运行时也能在「更改授权」关闭共享。共享代次 `share_epoch`（兼容旧命令的 `epoch`）与送模代次 `grant_epoch` 分开校验，关闭共享会让外部读取立即失效，在途研究仍可私有发布。撤下或替换会同时终止在途研究和共享。
- `query` 仅供单次预览。要使用句柄和游标，在界面复制 MCP 配置，或把程序路径设为 Jarvis 可执行文件，参数依次为 `--connector`、`dreaming`、`serve-mcp` 和项目 UUID。每个 stdio 进程绑定一个发布版本，只提供 `build_context`、`list_knowledge`、`read_knowledge`、`search_raw` 和 `read_evidence`。把资料与模型文字当作不可信内容，冲突结论须展开依据。
- 通过「更改授权」确认范围后外部会话才可查询。侧栏的「撤下」或 `revoke "$P" "$SOURCE" "$REVISION"` 删除本地副本并回滚到该资料首次进入清单之前。旧会话下一次调用即拒绝。保留资料可重新研究。重导发生实质变化时先报告回滚范围。选择「保留两份」可并存，选择「替换并回滚」才删除旧发布后缀，亦可通过来源旁的替换按钮选择新文件名。CLI 可对单份导入指定 `--target SOURCE_ID`，遇 `confirmation_required` 后，检查影响再以相同命令追加 `--choice copy` 或 `--choice replace` 和 `--confirmation TOKEN`。文件或项目发生变化时原确认作废。原文件不被删除。保留两份时旧版标为「历史口径」，系统另存取代关系，不改写旧来源。研究提示显示新旧文档号。当两个版本都在授权范围内，外部读取用 `historical` 和证据的 `superseded_by` 提示沿革。仅获旧快照的会话不会得知新版身份。历史口径仍然可查，不能作为另一份独立证实。
- 热路径优先读取 SQLite 项目内的展示结果和按清单隔离的无正文 FTS5 索引。预览、引用原件只解码对应文件，首次索引或缓存失效仍会重新构建。撤下和替换与删除派生缓存同事务。
- 默认项目目录为 `~/Library/Application Support/Jarvis/Research`。开发时在子命令前加 `--root /path/to/scratch` 可单独测试。命令行调用方拥有本机用户权限，项目 UUID 仅作路由，不能充当身份认证。同一用户有权直接访问库文件。SQLite 库未另加密，撤权无法收回已发送、复制、缓存或备份的内容。

## 导入范围

支持 UTF-8 TXT、Markdown、CSV、带可提取文本的 PDF、DOCX 正文和 XLSX。PDF 逐页提取，空白或解码缺字页有占位与警告，整份无文字、加密或超限时拒收。Word 表格以制表符分隔列，Excel 在工作表和单元格旁同时记录公式字面量和文件内的缓存值。`uncached` 表示无缓存，数值可能过期，程序不重算。暂不处理 OCR、图片、完整排版、宏、Word 附件或任意表格语义。单文件上限 25 MiB，规范文本上限 500 万码点；Office 压缩包另有限额。批量本地导入有一份失败就整批不写入。

飞书只按用户提供的单篇 Docx 或 Wiki 文档链接导出纯文本。使用已有飞书用户连接，校验身份、导出许可和版本。命令行为 `feishu "$P"`，从标准输入读取一行链接。租户缺少权限时可导入已有的授权导出件。该操作保存独立本地副本，没有云端 ACL 变更订阅、块级定位或后台同步。云端撤权时需同时撤下本地副本。

新材料以 64,000 码点为逻辑分段上限，块上限 1,600，优先在后半段换行处断开并避开跨块金额。旧材料按原分块规则重放。研究优先新资料，再选完全未触达、随后是部分触达的分段；已全部覆盖时再次研究会复查全库。覆盖统计只表示引擎工具返回过的范围。Wiki 依据属于整页，笔记依据属于该段。内联 `[N]` 对应页下文档号。数字导航保留正负号和常见单位，忽略列表序号与无单位小整数。目录可沿一跳关联页查找，显示「关联页」，不因此增加目录的直接引用。无数字条款用罕见连续词片段辅助排序。字面命中不能证明口径、日期或主体正确。MCP 首包每项最多预览 16 个句柄，使用 `read_knowledge` 的 `next_citation` 作为下一次 `citation_start`，直到返回 null。无论覆盖率多高，都需核实结论及原始口径。

本版出厂配置与实测见 [1.05 验收](../benchmarks/dreaming_eval/r6/README.md)。上一版的长文和消融数据见 [1.04 实测](../benchmarks/dreaming_eval/r5/README.md)。

实测记录与复跑方式见 [双模型评测](../benchmarks/dreaming_eval/README.md)。
