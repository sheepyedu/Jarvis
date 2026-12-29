"""Windowed token classification shared by the two encoders."""

import numpy as np


def softmax(a):
    values = np.exp(a - a.max(axis=-1, keepdims=True))
    return values / values.sum(axis=-1, keepdims=True)


WINDOW, OVERLAP = 256, 64


def encode(tok, text):
    enc = tok.encode(text)
    segments = [enc, *enc.overflowing]
    windows = []
    offsets = []
    for i, e in enumerate(segments):
        ids = np.asarray([e.ids], dtype=np.int64)
        feed = {"input_ids": ids, "attention_mask": np.ones_like(ids)}
        # Omit both special tokens. Keep the prediction nearer each window's centre.
        lo = 1 + (OVERLAP // 2 if i else 0)
        hi = ids.shape[1] - 1 - (OVERLAP // 2 if i + 1 < len(segments) else 0)
        offsets.extend(e.offsets[lo:hi])
        windows.append((feed, slice(lo, hi)))
    return windows, offsets


def merge(spans):
    result = []
    for a, b in sorted(spans):
        if result and a < result[-1][1]:
            result[-1] = (result[-1][0], max(result[-1][1], b))
        else:
            result.append((a, b))
    return result


def decode(outputs, offsets, text, tags):
    labels = softmax(np.concatenate(outputs, axis=0)).argmax(axis=1)
    spans = []
    current = None
    for (start, end), label in zip(offsets, labels, strict=True):
        if end <= start:
            continue
        if label == 0:
            current = None
            continue
        kind, name = tags[label].split("-", 1)
        if current is None or kind == "B" or current[2] != name:
            current = [start, end, name]
            spans.append(current)
        else:
            current[1] = max(current[1], end)
    valid = []
    for a, b, _ in spans:
        while a < b and text[a].isspace():
            a += 1
        while a < b and text[b - 1].isspace():
            b -= 1
        if b > a:
            valid.append((a, b))
    return merge(valid)
