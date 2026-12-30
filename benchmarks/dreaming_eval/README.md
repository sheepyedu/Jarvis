# 项目研究实测记录

2026-12-29，本地 Apple Silicon Mac，Python 3.12.16，Xcode 27.3，Codex CLI 0.180.0-alpha.5.1。Astra 6.3 使用本机 ChatGPT 登录态与 high 推理强度。方舟 DeepSeek 是显式备选。数据来自用户指定的 `pool_inputs`。这里只保留去掉正文、工具参数、账号、项目 UUID、用户路径与网络凭据的记录。公开的是检验方法和运行统计，原始语料、数据库、模型原文与完整私有日志均未收录。

## 如何读结果

[回归检查摘录](checks.txt) 保留了首次组合检查中的两项失败及其独立复跑结果。未运行 GUI 测试组。

- [汇总](summary.json) 由 [verify.py](verify.py) 从结构化轨迹重算。该脚本检查样本一致、量化字段、引用坐标、撤权断言和明显敏感字段，无法独立验证已删除的私有正文。
- [主通路](codex.json) 和 [备选通路](ark.json) 各有三次真实研究。先导入三篇（2,883 字符），再增加一篇（830 字符），另建项目导入全部四篇（3,713 字符）。两份文件的 samples 均按评测顺序编号，从 0 开始。材料按原文件中空行包围的三个短横线拆篇，记录原文位置、文章序号及 SHA-256。引擎自己的文档编号会随项目变化。每篇不足 1,600 字符，恰好各占一块。
- [评测脚本](run.py) 的四题检查发行、市价、收入差异与增持计划。gold 的三个整数分别是样本序号、截取文章内起点和终点。每个句柄都实际调用 read_evidence，与文件全文和修订号逐一比对。hit 要求首包可展开所有目标证据。same_page 仅表示给定字符串同时出现于一页 Wiki 正文，不能判断语义对错，写法和单位变化也会影响它。
- [默认命令](bundle-default.json) 使用四篇和真实签名应用，省略 provider，传入用户确认时的清单代次与发布头。grid 每行是从第一页到当前页累计可达的原文序号，查询限制为 8，最多检查 12 页。普通 budgets 对应默认 limit 的收入题。两组统计分开。
- [打包版 Astra](bundle-codex.json)、[方舟](bundle-ark.json)、[方舟 20 次上限](bundle-ark20.json) 只用营收数字有出入的最后两篇，按 0、1 重新编号。真实 Jarvis 可执行文件完成自检、导入、研究、冷读、五工具 stdio MCP、原文逐字核对、撤权和旧句柄拒绝。verified_ui_chunks 测的是 SwiftUI 使用的 show/evidence 命令，没有代替人逐按钮操作。三次实验均为独立项目，未固定模型采样或工具顺序。
- [离线对照](offline.json) 的 raw_only 使用同一份四篇材料与 FTS5，调用同一个 ContextManager，不提供 Wiki、笔记或模型。格式探针按每种扩展名的文件名排序取前五份，不足五份则全取。complete 表示切片还原了提取器给出的规范文本，无法证明源版面、OCR 或表格语义无损。whole 与 split 以固定工具脚本代替模型，在两份完整文件上实测两次相同长度的 read_sources 返回范围。未将两份完整文件发送给模型。

每个 events 元素只保存工具名、成败、计时、令牌计数或预定义模型元数据。ms 从获得项目快照后开始，在 SQLite 发布前停止，包括研究索引、线程和工具，不含 UI、自检、冷读及提交。rollback_ms 是单次本地撤权事务。tokens 是单研究上下文内累计上报量，包含历史输入。Astra 的 input/output/cached 来自线程累计用量，方舟的 input/output 为当前请求。禁止把不同厂商的 tokens 当成同价成本，或把每个累计值再相加。后期版本增加 effort、request 和 lead_calls 字段，早期运行未回填这些事件。

## 复跑

按[使用文档](../../docs/PROJECT_RESEARCH.md)构建，在仓库根执行。以下三项无需模型。第三项需要本地语料。

```sh
B=benchmarks/dreaming_eval
PY=connectors/.venv/bin/python
"$PY" "$B/verify.py" | diff -u "$B/summary.json" -
(cd connectors && .venv/bin/python -m pytest -q tests/test_dreamhost.py)
"$PY" "$B/offline.py" "$POOL" > /tmp/dreaming-offline.json
```

以下命令会发送选定的四篇或两篇材料并消耗模型额度。请先设置本地资料路径 `POOL`，并检查 `run.py` 中的样本选择。只在显式运行方舟时通过环境注入 `ARK_API_KEY`。不要在命令行参数、源码或报告中填写密钥。结果文件均写入新建的临时目录。

```sh
OUT=$(mktemp -d)
J="$PWD/macOS/.build/Derived/Build/Products/Release/Jarvis.app/Contents/MacOS/Jarvis"
"$PY" "$B/bundle.py" "$J" default "$POOL" "$OUT/bundle-default.json"
"$PY" "$B/run.py" codex "$POOL" "$OUT/codex.json"
"$PY" "$B/bundle.py" "$J" codex "$POOL" "$OUT/bundle-codex.json"
"$PY" "$B/run.py" ark "$POOL" "$OUT/ark.json"
"$PY" "$B/bundle.py" "$J" ark "$POOL" "$OUT/bundle-ark.json"
"$PY" "$B/bundle.py" "$J" ark "$POOL" "$OUT/bundle-ark20.json" --calls 20
```

每项只有一次独立运行。查询中的字面信号很强，完整项目只有四篇。比较结果仅反映这些条件，不能推出平均延迟、大项目收益或投资判断的正确率。
