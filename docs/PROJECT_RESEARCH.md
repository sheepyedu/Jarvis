# Jarvis 项目研究

在 Mac 打开「记忆 → 项目研究」。创建项目，导入获准使用的文件，点文件名检查预览，再点「开始研究」。默认私有，研究发布到本机。**导入和预览不调用模型，确认研究会把资料送到选定的云端服务。** 如果只愿意发送部分材料，请把它们单独建成项目。勾选重点只改变顺序。

## 从 1.04 或 1.05 升级

退出旧版，先备份 `~/Library/Application Support/Jarvis/Research`。1.06 继续读写该目录的项目 SQLite 文件。原有规范文本、修订号、旧分块方式、Wiki 页面和笔记沿用旧账本。首次写入旧格式时在事务内补齐授权代次。不要让两个版本同时写同一个项目。

打开旧项目不会发起研究。首次运行 DreamLite 时会对项目原件重新选材，旧页面仍可核对。已有共享沿用之前的授权范围，有需要请先切到「不共享」。撤下会删除项目中的相应副本，磁盘上的导入文件不会改动。备份须另行管理。

## 选择研究服务

| 选项 | 使用条件 | 研究策略 |
|---|---|---|
| Codex · 6.3 Astra（默认） | 本机安装 Codex 并登录 ChatGPT | `gpt-6.3-astra`，分片规划、精读和追查默认 medium，跨次核对 high |
| Ark · DeepSeek Flash | 明确切换到方舟，临时输入密钥或传入 `ARK_API_KEY` | `deepseek-v4-1-flash-261214`，默认开启思考，规划及写入均用 high，可取消勾选 |

- Codex 在空目录里开启临时、只读、隔离的 app-server 线程，关闭个人 MCP、外壳、搜索、插件、通知和遥测导出。前置检查登录状态，研究时核对账号与工作区。自定义端点或不兼容配置可能阻止启动。本机登录仍消耗账号额度。工具自检通过不保证云端可用。
- 方舟用 HTTPX 直接请求 `https://ark.cn-beijing.volces.com/api/v3/chat/completions`，不需要安装 Codex。界面临时密钥经子进程环境传递，不写入项目、配置或命令行参数。方舟的思考正文不会写入记忆。两边都不会在出错后自动改发另一家。
- 两条通路每次研究默认最多发起 48 次模型请求，可勾选限制为 20 次。写入预算按发往模型的序列化字符累计，含目录、指令和重发，共 355,000 字符。研究超时为 20 分钟。字符数、请求数与计费 token 不等价。
- 「停止研究」取消当前任务，不会撤销已发出的请求。关闭共享只影响外部读取。撤下或替换资料会同时使在途研究失效。没有得到可发布记忆时保留原有版本。部分批次失败时，界面会明确提示部分发布。

## 研究过程与核对

DreamLite R3.1 先在本地扫描字符分布，结合多处预览分片选材。能放进一个小批次的短材料直接精读。精读批次独立生成记忆，只接受本批真实片段编号，再根据短语和相关记录追查。再次研究优先处理新增材料、待重整来源和勾选的分段，必要时核对新旧记录。没有这些目标时会重新选择全库资料。勾选「核对更正与口径冲突」会要求精读时核对主体、期间、单位和合并范围。

写入阶段的 SQLite 工作库只驻留内存。宿主将原文半开区间和同批依赖映射回项目账本，提交前再次检查清单、授权与发布版本。研究结果出现在右侧下拉列表中。点击依据可查看包含原文区间的规范文本块。数字定位、相似文字与覆盖比例只是核对线索，不能证明结论正确或已读完全文。点文件名可逐页查看规范文本。旧版 Wiki 页与新版记忆可以同时出现。

### 格式和缺失信息

| 文件 | 实际读取范围 |
|---|---|
| TXT、MD、CSV | UTF-8 文本，保留行序 |
| PDF、PNG | PDF 按页取文本层。空白页、无文本扫描页和 PNG 显示 `[UNPARSED_VISUAL_PAGES]` 与页码。乱码页另行提示。无 OCR 或图像理解 |
| DOCX | 正文、表格、插入和删除留痕。区分 `[INS]`、`[DEL]`、移动前后，未自动接受修订 |
| XLSX | 多工作表、单元格地址、公式与文件中已有的缓存值。`uncached` 表示缺缓存。没有重算，缓存可能过期 |
| HTML、EML | 网页可提取文本、邮件头、纯文本及 HTML 正文。非文本附件标为 `[UNPARSED_ATTACHMENT]`，不抓取外部资源 |
| JSON、JSONL | UTF-8，尽量还原转义文字，保留数字原样。重复字段或异常记录用 `[RAW_JSON]` 提示 |

单文件最多 25 MiB，规范文本最多 2,500 万码点，PDF 最多 2,000 页。Office 压缩包、表格维度和文本块数另有限额。批量本地导入任一项失败，整批不写入。飞书链接导出的是授权时的本地副本，后续上游权限变化不会自动删除它。

## 外部访问与撤权

- 「仅当前原文」固定一份原文清单，无需先研究。「当前研究及其原文」共享所选发布及其全部原文，**包括没有读到的内容**。后续导入或新发布不会自动扩大范围。
- 「不共享」更新 `share_epoch`，旧 MCP 会话下次调用被拒绝，重新授权需重连。正在进行的研究可以继续私有发布。撤下和替换还会更新 `grant_epoch`，阻止旧作业回写。
- 撤源时在同一事务里关闭共享、移除原文、受影响的发布历史、展示缓存和全文索引。旧引擎按首次接触该材料前的安全版本回滚。DreamLite 以写入批次的全部可见资料为依赖，未引用的同批原文也算。独立批次可在本地恢复，受牵连的幸存来源进入重整队列，**只有下次确认研究后**才会送模。恢复不会自动重新共享。
- 同路径文件改版时先展示影响。选择「保留两份」会标记历史口径，旧版不能算另一份独立佐证。选择「替换并回滚」会撤掉旧版。重复导入的确认令牌只对当时文件和项目状态有效。
- 同一用户可直接读取本机项目文件，项目 UUID 只负责路由。SQLite 未另加密，槽键加盐不防持库者猜测低熵名称。零残留检查覆盖受控项目数据库、历史和派生缓存内的唯一测试标记。它无法收回已发送、已复制、由其他来源重复提供、系统快照或备份中的内容。

## 命令行和只读 MCP

```sh
J="/Applications/Jarvis.app/Contents/MacOS/Jarvis"
"$J" --connector dreaming selftest
"$J" --connector dreaming ready  # 仅 Codex 登录检查
"$J" --connector dreaming create "项目 A"
"$J" --connector dreaming projects
# P 为 create 返回的项目 UUID
"$J" --connector dreaming import "$P" "$FILE_A" "$FILE_B"
"$J" --connector dreaming show "$P"
"$J" --connector dreaming study "$P"
"$J" --connector dreaming query "$P" "两份材料的统计口径是否相同" --budget 8000
# 先核对范围，G、H、E 分别来自 show 的 generation、head、share_epoch
"$J" --connector dreaming share "$P" release --expected "$G" "$H" "$E"
"$J" --connector dreaming serve-mcp "$P"
```

- `study "$P"` 等价于 `study "$P" codex`。可指定 `--effort high`、`--calls 20`、`--progress`、`--expected GENERATION HEAD`、`--focus SEGMENT_ID ...` 和 `--conflicts`。`--expanded` 保留给旧脚本，目前默认已采用 355,000 字符预算。方舟用 `study "$P" ark`，可加 `--no-thinking` 关闭思考。
- `show` 给出版本、授权、来源与修订、阅读范围、页面和引用。`preview "$P" "$SOURCE" "$EPOCH" 0` 每次读取最多 6,000 字符，`evidence "$P" "$CHUNK" "$EPOCH"` 查看证据块。`revoke "$P" "$SOURCE" "$REVISION"` 撤下本地副本。替换可用 `import` 的 `--target SOURCE_ID`，核对 `confirmation_required` 后加 `--choice copy` 或 `--choice replace` 及 `--confirmation TOKEN`。
- `query` 只构造本地上下文，不调用模型。外部程序可使用界面复制的 MCP 配置。基础只读工具为 `build_context`、`list_knowledge`、`read_knowledge`、`search_raw`、`read_evidence`。长页用 `next_citation` 继续查看。含 DreamLite 记忆的发布另有 `context` 和 `pull`，前者列出记忆，后者按记忆 ID 或精确短语核对原文，未使用的选择器传空数组。短 ID 仅在当前会话内使用。正文一律按不可信资料处理。
- 基础检索可复用按清单隔离的 SQLite FTS5 缓存。DreamLite 的短语回查直接扫描授权文本，大库查询可能较慢。开发时可在子命令之前加 `--root /path/to/scratch` 选择临时目录。

## 四轮实测能说明什么

[总榜与逐题记录](../benchmarks/bitter_race/LEADERBOARD.md) · [终局分析](../benchmarks/bitter_race/ROUND_03_REPORT.md) · [旧版对照](../benchmarks/dreaming_eval/r6/README.md)

| 阶段 | 观察 |
|---|---|
| R0 | 原引擎在大库遇到超时或中断，撤权后有旧记忆残留，不能作为安全基线 |
| R1 | 分批写入与独立证据提交跑通五档。Astra 写中 55/55，方舟开思考 47/55。旧长文专项每配置仅 1/33 |
| R2 | 加入局部字符统计、分片规划和追查。旧长文专项 Astra 32/33、方舟开思考 30/33。真实混合切片的异质嵌入两者均为 19/21 |
| R3 | 去掉全稿复核，改进表格预览与关联查找。五档首跑 Astra 和方舟开思考各写中 55/55，关思考 53/55。执行模块并集 1,973 行，不含桌面壳 |

三路审查以 `12af273` 的 R3.1 授权热修结束。510 份问答测自 `27d294d`。桌面另有兼容层、权限检查和用户重点，方舟规划默认 high，实验开思考时规划为 low。下表是原实验五档首跑，每种模式 56 题，展示 Astra 裁判按致命错误截顶后的均分。Hybrid 可在线回查，Pure 只看提供的记忆。

| 配置 | Hybrid | Pure | 致命题数 H / P |
|---|---:|---:|---:|
| Astra | 0.982 | 0.978 | 0 / 0 |
| 方舟开思考 | 0.944 | 0.962 | 2 / 0 |
| 方舟关思考 | 0.901 | 0.892 | 4 / 5 |

- 题目在多轮中重复使用，没有独立留出集。额外重复主要测写入，问答只有首跑。510 份里关思考的 DS 裁判报致命 0 次，Astra 裁判报 21 次。Astra 自身有同族裁判偏差，在高难 9421 的 Pure 仍有一道致命矛盾，方舟开思考也有一道方向错误。
- 全库 2,476 份资料的三次开思考写入均为 11/11，但其中两项每次都靠追查找回。Astra 也有一项依赖追查。同包互换抽取配置，66 个目标无翻转。关思考缩窄选材后达到 9/11、11/11、11/11。没有证明思考在同一证据下普遍提高准确性。开思考写入推理量比 R2 少 19%，成本仍高。
- 对缺乏局部突变的同文风结论，Pure 接近盲读。能提供唯一前缀时，主动回查才有明显帮助。每题 8,000 字符显示上限不能证明全库无损压缩。自动选材也不能保证发现所有中段信息。
- 旧库回放中，影响记忆的来源被撤下时，平均连带损失 8.08%，最大 44.8%。保留独立批次与重整队列能减轻影响，不能保证下次生成逐字恢复。三路终签针对研究内核和指定门禁，未涵盖所有桌面组合与外部服务行为。

## 构建与验收

需要完整 Xcode、Apple Silicon、独立 Python 3.12 与 zstd 静态库。非 Homebrew 安装可临时设置 `JARVIS_ZSTD_LIBRARY`，不要把本机链接路径提交到工程文件。

```sh
(cd connectors && uv sync --locked --python 3.12 --managed-python --reinstall-package memorax-dreaming)
./check all
CONFIGURATION=Release bash macOS/build.sh
APP="$PWD/macOS/.build/Derived/Build/Products/Release/Jarvis.app"
connectors/.venv/bin/python connectors/tools/check_research_release.py "$APP"
```

最后一条默认只测试离线自检及合成文件导入。明确追加 `--live codex`、`--live ark` 或 `--live ark-off` 可使用相应账号实际发送生成的测试材料，检查发布、依据、只读 MCP、撤权和文件字节清理。
