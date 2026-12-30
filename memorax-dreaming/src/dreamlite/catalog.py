"""Format-neutral previews and content addressing. No durable copy or index."""

import heapq
import math
import re
import zlib
from collections import Counter
from pathlib import Path

import numpy as np

from .store import pack, require


def shifts(text):
    """Excess character surprisal in a short window relative to its local context."""
    if len(text) < 256:
        return []
    chars = np.frombuffer(text.encode("utf-32le"), dtype="<u4")
    counts = np.bincount(chars)
    weights = -np.log2(counts.clip(1))
    prefix = np.empty(len(chars) + 1)
    prefix[0] = 0
    np.cumsum(weights[chars], out=prefix[1:])
    centers = np.arange(64, len(text) - 63, 64)

    def average(radius):
        lo = np.maximum(centers - radius, 0)
        hi = np.minimum(centers + radius, len(text))
        return (prefix[hi] - prefix[lo]) / (hi - lo)

    contrast = average(64) - average(8192)
    top = np.argpartition(-contrast, min(127, len(contrast) - 1))[:128]
    peaks = []
    for i in top[np.argsort(-contrast[top])]:
        if contrast[i] <= 0:
            break
        c = int(centers[i])
        if all(abs(c - pos) >= 1024 for _, pos in peaks):
            peaks.append((float(contrast[i]), c))
            if len(peaks) == 8:
                break
    return peaks


def documents(db):
    return db.execute("SELECT id,title,body FROM readable ORDER BY id")


def sample_text(text, width):
    size = len(text)
    if size <= width:
        return " ".join(text.split())
    if text.startswith("["):
        # Sample cells from different rows, without spending every preview on repeated labels.
        text = re.sub(r"(?m)^\[[^\]\n]{1,80}\] (?=[A-Z]+[0-9]+=)", "", text)
        text = re.sub(r"(?m)(^|\t)[A-Z]+[0-9]+=", r"\1", text)
        size = len(text)
    k = width // 3
    if size > width:
        text = (
            text[:k]
            + " "
            + text[(size - k) // 2 : (size - k) // 2 + k]
            + " "
            + text[-k:]
        )
    return " ".join(text.split())


def words(text):
    for word in re.findall("[A-Za-z][A-Za-z0-9_-]{3,}|[\u3400-\u9fff]+", text):
        if word.isascii():
            yield word.casefold()
            yield from re.findall("[a-z]{4,}", word.casefold())
        else:
            for i in range(len(word) - 3):
                yield word[i : i + 4]


def linked(store, memory, selected, sources):
    """Query expansion by exact phrases in separate evidence batches."""
    vocab = Counter()
    for m in memory:
        vocab.update(set(words(m["title"] + " " + m["text"])))
    matches, df = {}, Counter()
    for n, _, text in documents(store.db):
        if n not in sources:
            continue
        sample = sample_text(text, 6000)
        terms = set(words(sample))
        hit = vocab.keys() & terms
        df.update(hit)
        if hit and n not in selected:
            matches[n] = (hit, len(terms))

    def weight(w):
        return math.log1p(len(sources) / df[w]) ** 2 * min(3, math.log1p(vocab[w]))

    scores = {
        n: sum(weight(w) for w in sorted(found) if df[w] > 1) / size
        for n, (found, size) in matches.items()
    }
    used = set()
    for n in sorted(scores, key=scores.get, reverse=True):
        signature = frozenset(matches[n][0])
        if signature in used or not scores[n]:
            continue
        used.add(signature)
        yield n, 0


def catalogue(store, sources, limit, *, contrast=True):
    """Space for ordinary previews and disjoint candidate intervals. No length sort."""
    heads, peaks, lengths = [], [], {}
    width = max(12, min(120, int(0.79 * limit / max(len(sources), 1)) - 18))
    for n, title, text in documents(store.db):
        if n not in sources or not text:
            continue
        lengths[n] = len(text)
        ext = Path(title).suffix[1:9].lower()
        heads.append((n, 0, ext, sample_text(text, width)))
        if contrast:
            for strength, pos in shifts(text):
                sample = " ".join(text[max(0, pos - 85) : pos + 105].split())
                peaks.append((strength, n, pos, ext, sample))
    # Stratify by content when even minimal previews would exhaust the budget.
    head_space = int(0.83 * limit)
    rows, lookup = [], {}
    used = 2

    def add(n, pos, ext, sample, stop):
        nonlocal used
        idx = len(lookup) + 1
        row = [idx, ext, sample]
        cost = len(pack(row)) + 1
        if used + cost > stop:
            return False
        used += cost
        rows.append(row)
        lookup[idx] = (n, pos)
        return True

    if sum(len(x[3]) + 17 for x in heads) > head_space:
        heads.sort(key=lambda x: zlib.crc32(pack(x).encode()))
    # Present like formats together, without dropping an entire format on overflow.
    if sum(len(x[3]) + 17 for x in heads) <= head_space:
        heads.sort(key=lambda x: x[2])
    for item in heads:
        if not add(*item, head_space):
            break
    head_count = len(rows)
    seen = set()
    for strength, n, pos, ext, sample in sorted(peaks, reverse=True):
        if len(seen) >= 160:
            break
        if sample in seen:
            continue
        if not add(n, pos, ext, sample, limit):
            break
        seen.add(sample)
    return rows, lookup, lengths, head_count


def search(store, phrases, count=12):
    """Score all matching blocks, including later matches within the same file."""
    words = list(
        dict.fromkeys(
            x.strip()
            for x in phrases
            if isinstance(x, str) and 2 <= len(x.strip()) <= 512
        )
    )
    if not words:
        return []
    totals = Counter()
    blocks = []
    for n, _, text in documents(store.db):
        local = {}
        for word in words:
            start = 0
            while (pos := text.find(word, start)) != -1:
                k = pos // 640
                row = local.setdefault(k, [pos, set()])
                row[1].add(word)
                totals[word] += 1
                start = (k + 1) * 640
        for pos, found in local.values():
            blocks.append(
                (n, pos, found, zlib.crc32(text[max(0, pos - 50) : pos + 150].encode()))
            )

    def rank(row):
        return (
            sum(
                math.log1p(len(blocks) / totals[w]) * math.log1p(len(w)) for w in row[2]
            ),
            row[3],
        )

    best = []
    seen = set()
    for n, pos, _, checksum in heapq.nlargest(count * 10, blocks, key=rank):
        if checksum in seen:
            continue
        seen.add(checksum)
        best.append((n, pos))
        if len(best) == count:
            break
    return best


def terms(text):
    result = set()
    for word in re.findall("[a-z0-9_]+|[\u3400-\u9fff]+", text.casefold()):
        if word[0] >= "\u3400":
            result.update(word[i : i + 2] for i in range(len(word) - 1))
        else:
            result.add(word)
    return result


def fit(memory, question, limit):
    if len(pack(memory)) <= limit:
        return memory
    q = terms(question)
    fixed = [m for m in memory if m.get("kind")]
    require(len(pack(fixed)) <= limit)

    def score(m):
        return len(q & terms(m["text"])) + 2 * len(q & terms(m["title"]))

    for row in sorted(
        (m for m in memory if not m.get("kind")), key=score, reverse=True
    ):
        if len(pack([*fixed, row])) <= limit:
            fixed.append(row)
    keep = {m["id"] for m in fixed}
    return [m for m in memory if m["id"] in keep]
