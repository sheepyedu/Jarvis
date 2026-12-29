"""Bounded previews and a content-only near-duplicate index. Never hide member IDs."""

import json
import re
import zlib
from collections import defaultdict
from pathlib import Path

from .store import pack


def preview(text, ext):
    if ext == "jsonl":
        # One example per record shape. Keep rare shapes visible in repetitive logs.
        examples = {}
        for line in text.splitlines():
            try:
                row = json.loads(line)
            except ValueError:
                break
            if isinstance(row, dict):
                examples.setdefault(tuple(row), list(row.values()))
        if examples:
            text = " | ".join(
                " ".join(str(x) for x in row)[:72]
                for row in list(examples.values())[:4]
            )
            return text
    return " ".join(text[:512].split())[:64]


def catalogue(store):
    index = defaultdict(set)
    signatures = {}
    rows = []
    for row in store.db.execute(
        "SELECT id,title,length(body),CASE WHEN title LIKE '%.jsonl' THEN body ELSE substr(body,1,1200) END FROM docs WHERE NOT suspended ORDER BY id"
    ):
        n, title, length, body = row
        ext = Path(title).suffix.lower().lstrip(".")
        sample = re.sub(r"[\W_\d]+", "", body[:800].casefold())
        grams = {zlib.crc32(sample[i : i + 5].encode()) for i in range(len(sample) - 4)}
        keys = sorted(grams)[:12]
        previous = set().union(*(index[g] for g in keys))
        match = next(
            (
                k
                for k in sorted(previous)
                if len(grams & signatures[k])
                >= 0.68 * min(len(grams), len(signatures[k]))
            ),
            None,
        )
        if match is not None:
            rows[match][3].append(n)
        else:
            for g in keys:
                index[g].add(len(rows))
            signatures[len(rows)] = grams
            rows.append([n, ext, preview(body, ext), [], length])
    return rows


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

    def relevance(item):
        return len(q & terms(item["text"])) + 2 * len(q & terms(item["title"]))

    rows = []
    for row in sorted(memory, key=relevance, reverse=True):
        if len(pack([*rows, row])) <= limit:
            rows.append(row)
    return rows
