# Jarvis 1.06 冻结版泛化实验

[评测报告](GENERALIZATION_REPORT.md) · [脱敏逐题账本](runs/generalization_v106.json) · [开跑前锁](LOCK.json)

## 不接触私有文件的复算

在仓库根目录运行 `python3 benchmarks/generalization_v106/audit.py`。只需要 Python 3.12 标准库。它验证脚本、配置和轮次，按各题两个裁判的原始分与严重标签重算截顶、确定性通过数和工具使用量，输出分组表及双裁判交叉计数。需要私有缓存才能复核源文字节、隐藏坐标、答案和每次裁判的原话。

## 仅从获授权原件重建试卷

使用 v1.06 的依赖锁、Apple Silicon Mac、Python 3.12、已解压的正式包及经授权的原件目录。以下过程离线，不需要账户。以仓库根为工作目录，先确认 `git diff v1.06 -- connectors memorax-dreaming macOS benchmarks/bitter_race` 为空。`JARVIS_APP` 预期位于 `$DIST/extracted/Jarvis.app`，原始 ZIP 与校验文件放在 `$DIST`。不要指向个人项目目录。

```sh
umask 077
export PYTHONDONTWRITEBYTECODE=1
P="$PWD/connectors/.venv/bin/python"
G="$PWD/benchmarks/generalization_v106"
export PYTHONPATH="$G:$PWD/memorax-dreaming/src:$PWD/connectors:$PWD/benchmarks/bitter_race:$PWD"
export POOL_INPUTS_DIR="/path/to/authorized/pool_inputs"
export JARVIS_APP="$DIST/extracted/Jarvis.app"
(cd "$DIST" && shasum -a 256 -c Jarvis-1.06-75-macOS-arm64.zip.sha256)
codesign --verify --deep --strict "$JARVIS_APP"
WORK="$(mktemp -d)/evaluation"
"$P" "$G/bootstrap.py" "$WORK"
G="$WORK/benchmarks/generalization_v106"
export PYTHONPATH="$G:$PYTHONPATH"
"$P" "$G/seal.py"
```

`bootstrap.py` 只写新建的私有目录。它通过正式解析器重新读取 2,476 份文件，按 `cohorts.json` 的路径摘要排除旧材料，并仅取旧三个种子的标题前缀用来去重。生成的是本实验需要的最小筛选资料，不能用于重建旧实验。若已有完整授权缓存，直接在原始评测目录运行 `rebuild.py`，会在独立临时目录重建并验证字节。Office 公共生成器包含两处时钟字段，重建器还原了原合成样本的归档时间和文档时间。任何哈希不符都应停止。不要覆盖原有锁或发布结果来消除差异。

## 执行一次新实验（会调用云服务、消耗额度）

只在获准发送测试资料时执行。需 ChatGPT 登录态 Codex、已注入进程环境的 `ARK_API_KEY`、连接器虚拟环境内与本次标签源码相同的非编辑安装。不要将密钥写到脚本或命令参数。所有终端沿用上一节环境。下面的发布、答题与诊断三个命令可在单独终端并发运行，各自保存私有结果。复现实验使用新的 WORK。已有原缓存的读者应先备份，避免任何写入。

```sh
"$P" "$G/publish.py"
"$P" "$G/campaign.py"
"$P" "$G/diagnostics.py"
"$P" "$G/mechanism.py"
# 等待上述命令全部结束
"$P" "$G/results.py"
"$P" "$G/audit.py"
"$P" "$G/drill.py"
"$P" "$G/tables.py" > "$G/TABLES.md"
```

- 写入端只接触材料和设置。宿主使用正式 `lite.study`，包验收走真实签名启动器与独立 stdio 客户端，原生组用 `Track.write`。脚本没有向写入模型传入问题、目标范围、重点提示或答案。
- 1.06 宿主提供证据工具，未内置聊天式自动问答命令。宿主 Hybrid 对照沿用正式引擎的原始提示词、工具定义、排序和引用检查，调用外部授权的 `context` 与 `pull`；Python 宿主用 FastMCP 的实际工具分派，正式包走 stdio。纯记忆组用独立 `python -m dreamlite` 进程，只传记忆、问题和预算，不传 L1 路径或工具。两种模式均需联网调用推理服务。
- 只检查第一份有效作答。模型内部重试与引用重试按发版逻辑执行，裁判仅在格式或传输失败时重试。已完成文件会被复用。答卷目录中 `.failed` 是运营错误记录，禁止按分数挑选重试。汇总时按锁定分母纳入缺测。
- `results.py --preview` 的阶段性汇总写到私有目录，尚未判完的答卷按零填充，不能用来报告最终成绩。没有完整资料时请只运行公开复算。
- 保护整个工作目录。中间文件包括原文、项目、答案、裁判理由以及脱敏前的调试日志。独立冷重建不包含旧卷完整题面，因此无法单独重算“是否出现在旧问题里”这项辅助核对。
