# PrivacyLocal 本地文本隐私校验器

[English](README.md) · [本机片段记忆与风险](REVIEW_MEMORY.zh-CN.md) · [独立小模型方案](FINETUNE.zh-CN.md)

这是一个**独立、待验证**的实验。它在本机 CPU 上找出可能涉及隐私的文字，供人核对。代码没有接入 Jarvis，不会主动打开微信、读取聊天记录或调用云端模型。当前只处理你主动输入的文字和 UTF-8 文本文件，图片、音频和二进制附件不在范围内。

## 一条文字如何得到结果

```mermaid
flowchart TD
    A["逐条输入文本"] --> B["Nano 和 Large 定位候选"]
    B -->|没有风险线索| C(["未发现证据"])
    B -->|有可疑片段或风险线索| D["本地规则检查格式和语境"]
    D -->|命中强规则| E(["确认隐私"])
    D -->|未命中强规则| F(["需要复核"])
    F -->|启用后优先| M["个人小模型初判<br/>规划中"]
    M -->|有把握| J["建议标为隐私或非隐私"]
    F -->|启用片段记忆| K["精确匹配本批或长期标注"]
    K -->|提示或无匹配| G["人工复核<br/>按需查看上下文"]
    F -->|未启用片段记忆| G
    J --> G
    M -->|仍不确定或出错| G
    G --> H["标注「不确定」样本<br/>更新复核队列和统计"]
    H -.->|用户授权后训练| M
    G --> I["纠正片段<br/>调整当前会话参数"]
    style C fill:#edf2f7,stroke:#64748b,color:#1e293b
    style E fill:#ffe4e6,stroke:#be123c,color:#881337
    style F fill:#fef3c7,stroke:#b45309,color:#78350f
    style M fill:#eef2ff,stroke:#4338ca,color:#312e81,stroke-width:2px,stroke-dasharray:6 4
```

**当前版本由人复核。** 启用[片段记忆](REVIEW_MEMORY.zh-CN.md)后，完全相同的候选可以显示先前的标注。提示不覆盖强规则，也不自动放行消息。

虚线框是[规划中的独立小模型](FINETUNE.zh-CN.md)。用户将此前「不确定」的样本标为隐私或非隐私，并明确同意后，才可用于训练。暂缓项不参与训练。未来启用后，小模型会先判断新的复核项，建议仍需人工核对。

例如，单独的 `102039485` 可能只是编号，默认会进入「需要复核」。加上 `QQ号：` 后，账号规则可以确认后面的数字。图中以复核项为例，其他结果也可人工纠正。**未发现证据、标成非隐私或预览已遮挡，都不能证明可以安全发送。**

程序把长文本切成最多 256 个 token、重叠 64 个 token 的窗口，合并两个模型的预测，再结合字段、关键词和分数决定是否运行规则。规则可以补充候选位置。只有强规则可以给出「确认隐私」。高召回模式将候选阈值从 0.10 降至 0.03，可能增加误报。分数未经概率校准。

## 本机启动

以下命令从仓库根目录开始，使用 CPython 3.12。先安装依赖并准备模型，再用虚构样本测试。

```sh
cd experiments/privacy-local
python3.12 -m venv .venv
source .venv/bin/activate
python -m pip install -r requirements.txt onnx==1.24.0
python prepare_models.py --download
python -m unittest discover -s tests -v
python -m privacy_local
```

- 安装依赖和 `--download` 需要联网。脚本向 Hugging Face 请求固定版本的三个公开文件，验证原文件和生成文件的 SHA-256。ONNX 包只用于准备模型。推理和反馈可以断网进行。
- 已备好原始 `model_q4.onnx`、`model_q4e.onnx` 和 `tokenizer.json` 时，可将下载命令换成 `python prepare_models.py --from-dir /path/to/originals`。默认输出到新目录 `models/`。脚本拒绝覆盖已有目录。换目录时使用 `--output`，启动时使用 `--models` 指向它。测试默认使用 `models/`。
- 页面只连接 `127.0.0.1` 上的随机端口。浏览器未自动打开时，使用 `python -m privacy_local --no-browser`，在本机打开终端打印的完整私密链接。请勿分享链接。点「退出」或按 Ctrl+C 停止服务。单独关闭标签页会让服务继续运行。

## 先用示例复核

macOS 可选[片段记忆](REVIEW_MEMORY.zh-CN.md)。在已准备好模型的虚拟环境中安装 `python -m pip install -r requirements-memory.txt`，用 `python -m privacy_local --review-memory` 启动。默认不启用。片段提示与整行标注、模型训练和参数导出相互独立。

1. 点击「批量评测 → 运行示例」，会看到六条虚构样本。点击行号看原文。选择「待复核」后，点第 4 行，展开前后各 1 条，即可看到同组的第 3 行。
2. 「是隐私」和「不是隐私」会把该行移出待复核队列。「暂缓」会保留该行。「撤销标注」可回退。这里的操作只影响当前批次的队列和统计，评测指标和模型参数保持不变。关闭批量窗口或重新评测时会清空该批标注。
3. 如需纠正某个具体值，点击「载入单条纠正」并确认。当前批次会清空，只有选中行会载入单条编辑器。也可直接在主界面点击「漏标示例」，选中 `SoftPebble` 后点击「是隐私」。对比「原版」和「当前」，再用「误报示例」检查同一个词作为配色名时的表现。

批量文件上限为 4,000,000 字节、1,000 条、合计 500,000 个 Unicode 码点。TXT 每个非空行一条。JSONL 每行一个对象，只有 `text` 必填。

```jsonl
{"text":"QQ号：102039485","group":"demo","private":1,"spans":[[4,13]]}
{"text":"102039485","group":"demo","private":1,"spans":[[0,9]]}
{"text":"明天见","group":"other","private":0,"spans":[]}
```

- `group` 采用对话临时代号。同一批中只按原始行序显示相同代号的内容。默认隐藏上下文，可选前后各 1、3、5 条，邻居每条最多显示 1,000 字。未分组的行彼此隔离。展开上下文只改变浏览器显示，检测仍逐条运行。
- `private` 为 0 或 1，`spans` 为从 0 开始、右端不含的 Unicode 码点区间。这些可选标注只用于计算指标。定位召回率是被覆盖的标注隐私字符比例。确认精确率是有标注且被确认为隐私的行中，实际标为隐私的比例。「需要复核」不计入确认。分母为零时显示横线。

## 当前反馈接口

`privacy_local.engine.Engine.call` 接收一个字典。下面的示例只在当前进程里运行。

```python
from privacy_local.engine import Engine

with Engine() as engine:
    text = "SoftPebble"
    result = engine.call({"action": "detect", "text": text})
    updated = engine.call({
        "action": "learn", "revision": result["revision"],
        "text": text, "start": 0, "end": len(text), "positive": True,
    })
    print(updated["original"]["decision"], updated["current"]["decision"])
    engine.call({"action": "undo", "revision": updated["revision"]})
```

| `action` | 输入与效果 |
| --- | --- |
| `info` | 返回 `revision`、生效更新次数 `steps`、可撤销次数 `undo`、是否有调整 `active` |
| `detect` | 非空 `text` 最多 32,768 个码点。可传电话地区 `region`，默认 `CN`，以及布尔值 `sensitive`，默认关闭高召回 |
| `learn` | 同上，另传 `revision`、`start`、`end` 和布尔值 `positive`。`true` 补标隐私，`false` 纠正误报。选区最多 512 个码点，影响与其相交的 token |
| `undo` / `reset` | 传 `revision`。撤销最近一次有效更新，最多保留 15 次，或清空全部调整和历史 |
| `export` / `import` | 传 `revision`。导出原始参数字典，或通过 `profile` 导入同版本参数并清除撤销记录 |

`detect` 和 `learn` 返回默认阈值下未纠正的 `original` 和当前设置下的 `current`。各自包含 `decision`（`private`、`review`、`no_evidence`）、候选区间 `spans`、强规则区间 `strong` 等。`learn` 还返回 `feedback`，包括调整前后分数、选区 token 数和是否发生变化。写操作后请使用最新 `revision`。无效选区、过期版本或不匹配的参数会抛出 `InputError`。

当前仅调整两个模型背景类 `O` 的输出增量，各 384 个数，共 768 个。原始 ONNX 权重保持固定。补标可能只把内容送入复核，负反馈也无法取消已有强规则命中。调整可能影响其他文本，应用未参与反馈的样本复测。独立小模型和批量 `finetune` 只在[方案](FINETUNE.zh-CN.md)中描述。

## 数据边界与验证

浏览器以带会话凭据的 `POST /api` 调用上述接口，并用 `exit` 关闭服务。请求体上限为 800,000 字节。服务检查 Host、Origin 和 `X-Local-Session`，不记录请求正文，不建立训练样本库。浏览器扩展、云输入法、剪贴板及系统副本不受工具控制。

参数和撤销历史默认只留在内存。`export` 返回明文数值。网页「参数管理」使用浏览器的 PBKDF2-SHA256 和 AES-256-GCM 加密生成 `.plocal`，口令留在浏览器。文件包含格式、模型标识、步数和增量，可能反映样本特征，请私下保管。不要提交原文、个人参数或模型下载文件。

可选的浏览器测试使用独立的无界面 Chromium 和虚构样本。激活上面的 Python 环境后执行下列命令。首次安装浏览器测试工具需要联网。

```sh
npm install --prefix artifacts/ui-check --no-save playwright-core@1.50.0
artifacts/ui-check/node_modules/.bin/playwright-core install chromium
NODE_PATH=artifacts/ui-check/node_modules node tests/browser.cjs
```

这些测试验证程序行为，尚未评估真实场景中的漏检率。[后续方案](FINETUNE.zh-CN.md)列出了评估方法和 Jarvis 接入边界。

## 模型来源

Powered by [newmean.ai](https://newmean.ai)。使用 [Nano](https://huggingface.co/newmean-ai/pii-nano) 和 [Large](https://huggingface.co/newmean-ai/pii-large) v1.1.0，见 [Apache 2.0](licenses/Apache-2.0.txt)、[Nano 声明](licenses/NOTICE-nano.txt)和 [Large 声明](licenses/NOTICE-large.txt)。[清单](privacy_local/models.json)记录版本、哈希和标签顺序。准备脚本将分类层已有输入增加为图输出，保留原有 logits 与量化权重。`axes.npy` 是由合成数据生成的固定投影基，供当前反馈算法使用。模型和分词器需单独准备。
