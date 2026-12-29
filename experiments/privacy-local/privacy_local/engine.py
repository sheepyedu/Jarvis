"""In-memory detection and explicit span feedback on frozen Newmean models."""

import hashlib
import io
import json
from collections import deque
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from threading import RLock
from time import perf_counter

import numpy as np
import onnxruntime as ort
from tokenizers import Tokenizer

from .policy import MASK_SCORE, REVIEW_SCORE, Evidence, complete, extra_values, trim
from .rules import apply_rules, pn
from .tokens import OVERLAP, WINDOW, decode, encode, merge, softmax
from .updates import HEAD_DIM, MAX_NORM, local_shift, normalized_scores, update_row
from .validation import InputError

HERE = Path(__file__).resolve().parent
DEFAULT_MODELS = HERE.parent / "models"
AXES_SHA256 = "4773cb5d84e9a514e2e9aeb9c0358624d7bfd28b7b98a9d6234761df7afdb713"
MAX_CHARS = 32768
NAMES = ("nano", "large")
FORMAT = "newmean-local-o-v1"


def read_asset(root, path, expected):
    data = (root / path).read_bytes()
    if hashlib.sha256(data).hexdigest() != expected:
        raise RuntimeError("Asset integrity check failed: " + path)
    return data


class Engine:
    def __init__(self, root=DEFAULT_MODELS, threads=2):
        root = Path(root)
        manifest = (HERE / "models.json").read_bytes()
        self.meta = json.loads(manifest)
        axes_raw = read_asset(HERE, "axes.npy", AXES_SHA256)
        self.identity = hashlib.sha256(manifest + axes_raw).hexdigest()
        ort.disable_telemetry_events()
        self.tags = self.meta["tags"]
        self.tok = Tokenizer.from_buffer(
            read_asset(root, "tokenizer.json", self.meta["tokenizer"])
        )
        self.tok.no_padding()
        self.tok.enable_truncation(max_length=WINDOW, stride=OVERLAP)
        opts = ort.SessionOptions()
        opts.intra_op_num_threads = threads
        opts.inter_op_num_threads = 1
        opts.add_session_config_entry("session.intra_op.allow_spinning", "0")
        opts.log_severity_level = 4
        self.sessions = [
            ort.InferenceSession(
                read_asset(root, k + ".onnx", self.meta[k]["sha256"]),
                opts,
                providers=["CPUExecutionProvider"],
            )
            for k in NAMES
        ]
        self.pool = ThreadPoolExecutor(max_workers=1)
        self.lock = RLock()
        self.weights = np.zeros((2, HEAD_DIM), dtype=np.float64)
        self.history = deque(maxlen=15)
        self.steps = self.revision = 0
        self.axes = np.load(io.BytesIO(axes_raw), allow_pickle=False)

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.close()

    def close(self):
        self.pool.shutdown()

    def forward(self, text):
        windows, offsets = encode(self.tok, text)

        def run(i):
            out = []
            features = []
            for feed, keep in windows:
                tensor = self.sessions[i].run(
                    ["logits", self.meta[NAMES[i]]["hidden"]], feed
                )
                out.append(tensor[0][0, keep])
                features.append(tensor[1][0, keep])
            return np.concatenate(out), np.concatenate(features)

        first = self.pool.submit(run, 0)
        second = run(1)
        return (first.result(), second), offsets, len(windows)

    def evidence(self, text, outputs, offsets, weights):
        adjusted = []
        spans = []
        bounds = [trim(text, a, b) for a, b in offsets]
        for (raw, h), delta, axis in zip(outputs, weights, self.axes):
            logits = raw.copy()
            if delta.any():
                # H(W_O - delta) + b_O, other 26 output rows unchanged.
                # Trust only substantial changes. Small shifts on unrelated tokens
                # otherwise change many borderline candidates after one correction.
                logits[:, 0] -= local_shift(h - (h @ axis.T) @ axis, delta)
            spans.extend(decode([logits], offsets, text, self.tags))
            prob = 1 - softmax(logits.astype(np.float64))[:, 0]
            if not np.isfinite(prob).all():
                raise InputError("检测出错，请重新启动。")
            prob[[a >= b for a, b in bounds]] = 0.0
            adjusted.append(prob)
        return Evidence(
            text, merge(spans), bounds, np.maximum(*adjusted), np.minimum(*adjusted)
        )

    def view(self, ev, region, threshold, force_rules=False):
        relaxed = ev.relaxed(threshold)
        guard = complete(ev.text, relaxed + extra_values(ev.text))
        initial = ev.decision(guard, ev.contextual())
        if force_rules and initial == "no_evidence":
            initial = "review"
        res = apply_rules(
            ev.text, {"decision": initial, "spans": guard}, region, explain=True
        )
        strong = merge([(h["start"], h["end"]) for h in res["hits"] if h["confirm"]])
        return {
            "decision": res["decision"],
            "spans": res["spans"],
            "peak": round(float(ev.high.max(initial=0)), 8),
            "model": relaxed,
            "strong": [list(span) for span in strong],
            "rules": res["rules_ran"],
        }

    def info(self):
        return {
            "steps": self.steps,
            "undo": len(self.history),
            "revision": self.revision,
            "active": bool(self.weights.any()),
        }

    def profile(self):
        return {
            "format": FORMAT,
            "model": self.identity,
            "steps": self.steps,
            "weights": self.weights.tolist(),
        }

    def load_profile(self, data):
        if (
            not isinstance(data, dict)
            or set(data) != {"format", "model", "steps", "weights"}
            or data.get("format") != FORMAT
            or data.get("model") != self.identity
        ):
            raise InputError("参数与当前模型不匹配。")
        w = data.get("weights")
        steps = data.get("steps")
        if (
            type(steps) is not int
            or not 0 <= steps < 10**8
            or type(w) is not list
            or len(w) != 2
            or any(
                type(row) is not list
                or len(row) != HEAD_DIM
                or any(
                    type(x) not in (float, int) or not -MAX_NORM <= x <= MAX_NORM
                    for x in row
                )
                for row in w
            )
        ):
            raise InputError("参数文件格式错误。")
        weights = np.array(w, dtype=np.float64)
        if (
            not np.isfinite(weights).all()
            or np.linalg.norm(weights, axis=1).max() > MAX_NORM + 1e-6
        ):
            raise InputError("参数超出范围。")
        self.history.clear()
        self.weights = weights
        self.steps = steps
        self.revision += 1

    def call(self, data):
        with self.lock:
            return self._call(data)

    def _call(self, data):
        if not isinstance(data, dict):
            raise InputError("请求无效。")
        action = data.get("action")
        if action == "info":
            return self.info()
        if action in ("undo", "reset", "learn", "export", "import") and (
            type(data.get("revision")) is not int or data["revision"] != self.revision
        ):
            raise InputError("参数已变化，请刷新页面后再提交。")
        if action == "export":
            return self.profile()
        if action == "import":
            self.load_profile(data.get("profile"))
            return self.info()
        if action == "reset":
            self.weights.fill(0)
            self.history.clear()
            self.steps = 0
            self.revision += 1
            return self.info()
        if action == "undo":
            if not self.history:
                raise InputError("没有可撤销的反馈。")
            self.weights, self.steps = self.history.pop()
            self.revision += 1
            return self.info()
        if action not in ("detect", "learn"):
            raise InputError("操作不支持。")
        text = data.get("text")
        region = data.get("region", "CN")
        if not isinstance(region, str) or region not in pn.SUPPORTED_REGIONS:
            raise InputError("电话地区不支持。")
        if not isinstance(text, str) or not text.strip():
            raise InputError("请先输入文字。")
        if len(text) > MAX_CHARS:
            raise InputError("单次最多 32,768 个字符，请分段检测。")
        if any(0xD800 <= ord(c) <= 0xDFFF for c in text):
            raise InputError("文本包含无效的 Unicode 字符。")
        level = REVIEW_SCORE if data.get("sensitive") is True else MASK_SCORE
        if action == "learn":
            start, end, positive = (data.get(k) for k in ("start", "end", "positive"))
            if not (
                type(start) is int
                and type(end) is int
                and 0 <= start < end <= len(text)
                and type(positive) is bool
            ):
                raise InputError("请选中需要纠正的片段。")
            if end - start > 512:
                raise InputError("请只标出隐私值或误报片段，每次最多 512 字。")
        begin = perf_counter()
        outputs, offsets, windows = self.forward(text)
        ev = self.evidence(text, outputs, offsets, np.zeros_like(self.weights))
        base = self.view(ev, region, level)
        original = self.view(ev, region, MASK_SCORE) if level != MASK_SCORE else base
        before = (
            ev
            if not self.weights.any()
            else self.evidence(text, outputs, offsets, self.weights)
        )
        new = before
        adjustment = None
        if action == "learn":
            indices = [
                i
                for i, (a, b) in enumerate(ev.offsets)
                if a < b and a < end and b > start
            ]
            if not indices:
                raise InputError("选区内没有可训练的 token。")
            changed = np.stack(
                [
                    update_row(
                        w, h[indices], normalized_scores(out[indices]), positive, axis
                    )
                    for (out, h), w, axis in zip(outputs, self.weights, self.axes)
                ]
            )
            new = self.evidence(text, outputs, offsets, changed)
            adjustment = {
                "before": float(before.high[indices].mean()),
                "after": float(new.high[indices].mean()),
                "changed": not np.array_equal(changed, self.weights),
                "tokens": len(indices),
            }
        # A negative update never removes an existing strong rule decision.
        result = self.view(
            new, region, level, force_rules=base["decision"] == "private"
        )
        if adjustment and adjustment["changed"]:
            self.history.append((self.weights.copy(), self.steps))
            self.weights = changed
            self.steps += 1
            self.revision += 1
        return dict(
            **self.info(),
            original=original,
            current=result,
            feedback=adjustment,
            tokens=len(offsets),
            windows=windows,
            elapsed=round((perf_counter() - begin) * 1000, 1),
        )
