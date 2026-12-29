# Jarvis 1.04 项目研究验收

2026-12-29，Apple Silicon Mac，Codex CLI 0.180.0-alpha.5.1，Python 3.12.16，Xcode 27.3。[汇总数据](summary.json) · [本地检查](checks.txt) · [校验脚本](summarize.py)。公开记录只含统计、工具名、位置、数值和预置题。私有材料、模型原文、登录信息和工作库均留在发布树之外。

## 主通路与长文

[首次研究](long1.json) 和 [增量研究](long2.json) 通过实际登录的 Codex 运行 `gpt-6.3-astra`，请求 high。两份完整文件为 `clip_83e392e9.md` 与 `clip_42980653.md`。首轮用 354,451 / 355,000 工具返回字符，触达 223 / 378 块，去重覆盖 317,754 / 560,354 个码点。第二轮用 354,560，触达累计 378 块，新增 242,600 码点。两轮耗时 538.094 和 473.024 秒，上报累计 4,313,772 和 3,340,720 tokens。索引、元数据、重复阅读、Wiki 回读和转义均可能消耗预算。统计只测工具返回范围，不能据此判断模型记住或理解了全部内容。

两轮都有真实 contextCompaction 事件，压缩后成功的 create/update/merge Wiki 操作分别为 4、7 次。第二轮达到 48 次工具上限，发布了 20 页。独立冷启动[复核](long-review.json)逐个展开每页所有句柄窗口，分别核对 1,359 和 2,156 个页级引用（包含跨页重复引用）。这能证明发布后的引用可回读。无法证明模型在压缩后重新看过所有引用的原句。两轮均使用 [long_run.py](long_run.py) 中的压力指令，要求读满预算，第二轮额外提示已覆盖区间。不能外推为默认交互点击两次就能全覆盖。

events 中的 context 是研究上下文编号，模型和强度在开头，role、limit、reason 在阶段事件中。Codex 的 last_input 是每次通知上报的单次输入，input / cached / output / tokens 是该上下文累计值，压缩事件附近可能有零值或重复通知。方舟的 input / output 是单请求口径。按各上下文末条 tokens 求和，不能逐行加累计值，也不能当成价格或订阅剩余额度。时间从加载完快照开始，到提交事务前为止。

## 读端和研究端对照

[百万字实验](million-eval.json) 保持四份原始文件和原题的指定出处。旧固定切片 704 块、1,123,065 码点，同样 8,000 字符首包、limit=8，从单字 0/4 到混合 4/4。换成当前换行切片 757 块，分别 1/4、4/4。换两道口语化题后，混合检索只有 2/4。没有将完整四份资料送模。wide 是 limit=20，最多三页，最多 40 次展开。

中型库有 74 份、75 块、88,901 码点，含 4 篇真实剪报、10 份定向合成材料及 60 份合成干扰。题目与逐字金标见 [corpus.py](corpus.py)。题目在研究前固定，没有交给研究模型。选文及合成口径经过逐项核对，未取得独立人工盲审签字。此为工程留出集，材料中的财务数字没有被当成现实真值。

- [Astra，混合索引研究](mixed-eval.json) 与 [Astra，单字索引研究](legacy-eval.json) 对同一份 SQLite 初始快照分别研究。每个独立发布冻结后，经同一 stdio MCP 客户端实现对照 single / mixed × raw / combined。后者含发布的 Wiki 和笔记。两次 Astra 均无笔记。每个单元新开会话，防止句柄跨组。每个发布内只改读端条件。
- 两个发布中，纯 L1 的首包都为 7/10，加入 Wiki 后均为 9/10。实际增益来自更正和分部口径题。电信收入题和完整代号题纯 L1 也可达。事后探索仅问「昆仑」时，裸检索缺一份，混合索引研究的 Wiki 3 次展开可集齐。全局冲突要求两组更正共四个区间，Astra 的首包未集齐；另从目录逐页浏览，混合索引研究的发布在 5 页、16 份展开内取齐。
- [方舟备选](ark-eval.json) 使用同一项目初态，限制 20 次，实际 17 次，返回覆盖 36,673 码点。组合首包 10/10，页级依据较宽，不能解释为判断更准。上述对照未固定生成随机性，每个研究条件只有一次。
- [score.py](score.py) 的 hit 要求实际 read_evidence 的全文和版本一致，并按来源序号、修订号和半开区间并集覆盖目标。steps 分层记录第几条金标已到达。首包 8,000 字符，最多 3 页、24 次不同句柄展开。first_complete 包含首次齐备的页数、展开次数、总 RPC 和紧凑 JSON 返回字符数。无答案题只报告取回条数，不计入分母；有返回项不等于模型作出了错误回答。探索题不加入预设十题的分数。
- 数字按正文出现次数，排除简单引用角标和 W 编号，保留字面写法。cited 表示在本页某个引用块找到，other 只在其他块找到，missing 表示全库未逐字找到。单位换算、中文数字转写、计算值、章节号和标点都会影响这一指标，不能据此定性幻觉、泄密或因果关系。混合研究 Astra 是 231 / 20 / 14，方舟是 166 / 38 / 33。

## 本机验收与复现

[六种格式](inventory.json) 全量枚举 1,641 份，其中 1,628 份提取并平铺还原成功，4 份整篇无文本、3 份加密或超限 PDF、6 份超长表格未接收。原池其他格式未导入。未做 OCR 或真实租户的飞书权限试验。[账号探针](auth-probe.json) 验证本机原登录成功，空文件和空钥匙串配置均安全拒绝。没有切换真实用户账号或强制刷新令牌，没有验证只存钥匙串的有效登录。发送前撤权、额外工具和账号切换由自动化测试覆盖。

实际安装包解压后分别跑 [默认 Astra](zip-default.json) 和 [显式方舟](zip-ark.json)。先确认初始私有，再开放指定发布，核对五个只读工具、原文及撤权。两条路径样本数不同，不做速度排名。CLI 走实际签名程序；通用 GUI 组未逐按钮覆盖新增面板。

在仓库根按[构建说明](../../../docs/PROJECT_RESEARCH.md)安装依赖。以下第一组可离线运行。POOL 指向本机获授权语料所在目录。

```sh
B=benchmarks/dreaming_eval/r5
PY=connectors/.venv/bin/python
"$PY" "$B/summarize.py" | diff -u "$B/summary.json" -
"$PY" "$B/inventory.py" "$POOL"
"$PY" "$B/score.py" million "$POOL"
```

下列步骤会向模型发送材料。先审核文件范围、保密许可和额度。WORK 内有私有原文及生成内容，严禁提交。方舟仅在显式选择时需要环境变量 ARK_API_KEY。J 为已解压的 Jarvis.app/Contents/MacOS/Jarvis。

```sh
WORK=$(mktemp -d)
"$PY" "$B/long_run.py" "$POOL" "$WORK/long"
"$PY" "$B/long_review.py" "$WORK/long"
"$PY" "$B/medium.py" "$POOL" "$WORK/medium" init
for mode in mixed legacy ark
do
  "$PY" "$B/medium.py" "$POOL" "$WORK/medium" "$mode"
  "$PY" "$B/score.py" "$mode" "$WORK/medium" > "$WORK/$mode-eval.json"
done
"$PY" "$B/../bundle.py" "$J" default "$POOL" "$WORK/zip-default.json"
"$PY" "$B/../bundle.py" "$J" ark "$POOL" "$WORK/zip-ark.json" --calls 20
```
