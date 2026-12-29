# PrivacyLocal text privacy checker

[简体中文](README.zh-CN.md) · [Review memory and risks](REVIEW_MEMORY.md) · [Independent classifier proposal](FINETUNE.md)

This **standalone experiment** highlights potentially private text for human review on a local CPU. It runs separately from Jarvis. It has no chat connector, reads only the text and UTF-8 files you supply, and makes no cloud model calls. Images, audio and binary attachments are outside its scope.

## How a message is checked

```mermaid
flowchart TD
    A["One message at a time"] --> B["Nano and Large find candidates"]
    B -->|No risk signals| C(["No evidence"])
    B -->|Possible span or risk signal| D["Local rules check format and context"]
    D -->|Strong match| E(["Private"])
    D -->|No strong match| F(["Needs review"])
    F -->|First when enabled| M["Personal classifier<br/>Proposed"]
    M -->|Confident| J["Suggest private<br/>or non-private"]
    F -->|Review memory enabled| K["Exact match against session or saved labels"]
    K -->|Hint or no match| G["Human review<br/>Optional context"]
    F -->|Review memory disabled| G
    J --> G
    M -->|Unsure or error| G
    G --> H["Label an uncertain row<br/>Update queue and counts"]
    H -.->|Train with consent| M
    G --> I["Correct a span<br/>Adjust this session"]
    style C fill:#edf2f7,stroke:#64748b,color:#1e293b
    style E fill:#ffe4e6,stroke:#be123c,color:#881337
    style F fill:#fef3c7,stroke:#b45309,color:#78350f
    style M fill:#eef2ff,stroke:#4338ca,color:#312e81,stroke-width:2px,stroke-dasharray:6 4
```

**A person reviews uncertain items.** With [review memory](REVIEW_MEMORY.md) enabled, an exact candidate match can show a previous label. Hints cannot override strong rules or authorize release.

The dashed box shows the [proposed independent classifier](FINETUNE.md). Training would use previously uncertain rows that the user labels private or non-private and explicitly approves for training. Deferred rows stay out. Once enabled, the classifier would assess new review items first. A person would still check its suggestions.

For example, `102039485` alone could be a reference number and goes to review by default. With the prefix `QQ号：`, an account rule can confirm the digits. The diagram shows the review path. You can also correct other results. **A negative label, a masked preview or a result of “no evidence” cannot establish that a message is safe to send.**

The detector processes up to 256 tokens per window with 64 tokens of overlap. It combines predictions from both models with field patterns, keywords and scores to decide when to run the rules. Rules can add spans. Only strong matches can confirm a private message. High recall lowers the candidate threshold from 0.10 to 0.03 and can increase false positives. The scores are uncalibrated.

## Run locally

Start at the repository root with CPython 3.12. Prepare the assets before entering any text. All included tests use invented examples.

```sh
cd experiments/privacy-local
python3.12 -m venv .venv
source .venv/bin/activate
python -m pip install -r requirements.txt onnx==1.24.0
python prepare_models.py --download
python -m unittest discover -s tests -v
python -m privacy_local
```

- Dependency installation and `--download` need network access. The script fetches three public files at pinned revisions from Hugging Face and verifies SHA-256 hashes before and after preparation. Only preparation requires the `onnx` package. Detection and feedback work offline.
- If you have the original `model_q4.onnx`, `model_q4e.onnx` and `tokenizer.json`, substitute `python prepare_models.py --from-dir /path/to/originals` for the download step. The destination defaults to `models/` and must be new. For a different directory, pass `--output` to the script and `--models` to the app. The tests use `models/` by default.
- The browser connects to a random port on `127.0.0.1`. If automatic launch fails, run `python -m privacy_local --no-browser` and open the full private link on the same machine. Keep that link private. Click **退出** or press Ctrl+C to stop the server. Closing a tab leaves the server running.

## Try a review

On macOS, [review memory](REVIEW_MEMORY.md) is optional and off by default. After model setup, run `python -m pip install -r requirements-memory.txt` in the active environment, then `python -m privacy_local --review-memory`. Clip hints are separate from row labels, model updates and profile exports.

The current UI is in Chinese.

1. Choose **批量评测 → 运行示例** to evaluate six invented rows. Click a line number to inspect the original. Filter by **待复核**, select row 4 and expand the context by one row to see row 3 from the same group.
2. **是隐私** (private) and **不是隐私** (non-private) remove the row from the pending queue. **暂缓** (defer) keeps it pending. **撤销标注** undoes a label. These actions only update the queue and review counts. Evaluation metrics and model parameters stay unchanged. Closing or rerunning the batch clears its labels.
3. To correct a particular value, choose **载入单条纠正** and confirm. This clears the batch and opens only the selected row in the editor. Alternatively, click **漏标示例** in the main window, select `SoftPebble` and choose **是隐私**. Compare **原版** (baseline) with **当前** (current). Use **误报示例** to check the same word as a color name.

Each batch accepts up to 4,000,000 bytes, 1,000 rows and 500,000 Unicode code points in total. TXT uses one nonblank line per row. JSONL takes one object per line. Only `text` is required.

```jsonl
{"text":"QQ号：102039485","group":"demo","private":1,"spans":[[4,13]]}
{"text":"102039485","group":"demo","private":1,"spans":[[0,9]]}
{"text":"明天见","group":"other","private":0,"spans":[]}
```

- Use a temporary conversation ID for `group`. Context is hidden by default. Show up to 1, 3 or 5 rows on each side in original file order within the same group. Each neighbor displays at most 1,000 code points. Ungrouped rows stay isolated. Expanding context only changes the browser view. Each row is evaluated individually.
- Optional `private` (0 or 1) and `spans` (zero-based, half-open Unicode code point ranges) are evaluation labels. Span recall measures the fraction of annotated private characters covered. Confirmation precision measures how many labeled rows classified as private have a positive label. Review cases are excluded from confirmations. A dash denotes a zero denominator.

## Current feedback API

`privacy_local.engine.Engine.call` takes a dictionary. This example runs entirely in process.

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

| `action` | Input and effect |
| --- | --- |
| `info` | Return `revision`, effective update count `steps`, undo depth `undo` and adjustment flag `active` |
| `detect` | Nonblank `text` up to 32,768 code points. Optional phone `region` defaults to `CN`. Boolean `sensitive` enables high recall and defaults to false |
| `learn` | Same input plus `revision`, `start`, `end` and boolean `positive`. Use `true` for a missed private value or `false` for a false positive. Select up to 512 code points. Updates apply to overlapping tokens |
| `undo` / `reset` | Pass `revision` to undo the last effective update, with up to 15 available, or clear all adjustments and history |
| `export` / `import` | Pass `revision` to return a raw profile dictionary or supply a compatible `profile` to replace adjustments and clear undo history |

`detect` and `learn` return the unadjusted, default-threshold `original` and the `current` result at your chosen settings. Each includes `decision` (`private`, `review` or `no_evidence`), candidate `spans` and strong rule ranges `strong`. The `feedback` object for `learn` includes before and after scores, token count and whether parameters changed. Use the latest `revision` after mutations. Invalid spans, stale revisions and incompatible profiles raise `InputError`.

The two models have 384 adjustable output deltas each for the background class `O`, 768 numbers total. The ONNX weights stay fixed. A positive correction may only move a message into review. A negative correction cannot override an existing strong rule. Feedback can affect unrelated inputs, so retest on held-out examples. The independent classifier and batch `finetune` action are [proposals](FINETUNE.md).

## Data handling and verification

The browser uses authenticated `POST /api` for these actions and `exit` to stop the server. The request limit is 800,000 bytes. The server checks Host, Origin and `X-Local-Session`. It does not log request bodies or build a training corpus. Browser extensions, cloud keyboards, the clipboard and OS copies are outside its control.

Adjustments and undo history live in memory by default. The `export` API returns unencrypted numbers. In the UI, **参数管理** encrypts a `.plocal` file in the browser with PBKDF2-SHA256 and AES-256-GCM. The passphrase stays in the browser. Profiles contain a format, model identifier, step count and deltas. Treat them as sensitive because they may reflect examples. Keep inputs, personal profiles and downloaded weights out of Git.

The optional browser check uses a fresh headless Chromium context and invented data. With the Python environment active, run the following. Initial installation of the test tools needs network access.

```sh
npm install --prefix artifacts/ui-check --no-save playwright-core@1.50.0
artifacts/ui-check/node_modules/.bin/playwright-core install chromium
NODE_PATH=artifacts/ui-check/node_modules node tests/browser.cjs
```

These checks cover behavior. Real-world miss rates remain unmeasured. The [proposal](FINETUNE.md) describes evaluation and potential Jarvis integration.

## Model provenance

Powered by [newmean.ai](https://newmean.ai). [Nano](https://huggingface.co/newmean-ai/pii-nano) and [Large](https://huggingface.co/newmean-ai/pii-large) v1.1.0 are covered by [Apache 2.0](licenses/Apache-2.0.txt), the [Nano notice](licenses/NOTICE-nano.txt) and the [Large notice](licenses/NOTICE-large.txt). The [manifest](privacy_local/models.json) pins revisions, checksums and label order. Preparation exposes the existing classifier input as an additional graph output, retaining the original logits and quantized weights. `axes.npy` is a fixed projection basis derived from synthetic data for the current feedback algorithm. Prepare the models and tokenizer separately.
