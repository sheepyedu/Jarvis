"""Literal navigation. Matching a signed token and its unit still cannot prove a claim."""

import re
from collections import Counter, defaultdict

_NUMBER = re.compile(
    r"(?<![\d.])(?P<value>[+\-−＋－]?(?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d+)?)"
    r"(?!\d|\.\d)(?P<unit>[ \t]*(?:(?:万亿|亿|万|千)?(?:美元|人民币|港元|元|股)|"
    r"个百分点|基点|万元|万|亿|倍|年|月|日|天|个月|%|％|‰|bp\b))?"
)
_MASK = re.compile(
    r"\[\s*\d+(?:\s*[,，、-]\s*\d+)*\s*\]|(?<![A-Za-z])W\d+|§\d+|"
    r"^[ \t]*(?:\d+[.)、](?!\d)|[（(]\d+[）)])",
    re.MULTILINE,
)


def amounts(body):
    # Mask in place: dropping a citation can conflate two different numbers.
    text = _MASK.sub(lambda m: " " * len(m[0]), body)
    for m in _NUMBER.finditer(text):
        value, unit = m.group("value"), m.group("unit")
        if not unit and "." not in value and sum(c.isdigit() for c in value) < 3:
            continue
        yield value + (unit or "").strip(), m.start(), m.end()


def numbers(body):
    return [token for token, _, _ in amounts(body)]


def _phrases(text):
    return {
        word[i : i + 3]
        for word in re.findall(r"[\u3400-\u9fff]{3,}", text)
        for i in range(len(word) - 2)
    }


def locate(page, chunks, pages=None):
    matches = {x: [] for x in numbers(page.body)}
    scores = Counter()
    phrases = _phrases(page.title + "\n" + page.body)
    found = defaultdict(list)
    refs = page.citations
    if not refs and pages:
        refs = tuple(
            dict.fromkeys(
                r for key in page.links if key in pages for r in pages[key].citations
            )
        )
    for ref in refs:
        c = chunks[ref.key]
        seen = set()
        for x, start, _ in amounts(c.text):
            if x in matches and x not in seen:
                seen.add(x)
                matches[x].append((ref.key, c.source_spans[0][0] + start))
        if phrases and len(refs) > 16:
            for phrase in phrases & _phrases(c.text):
                found[phrase].append(ref.key)
    for hits in matches.values():
        for key, _ in hits:
            scores[key] += 1 / len(hits)
    for keys in found.values():
        if len(keys) <= 3:
            for key in keys:
                scores[key] += 0.12 / len(keys)
    # Linked hits are navigation only. Never promote a linked source to a direct citation.
    ordered = sorted(page.citations, key=lambda r: -scores[r.key])
    return ordered, matches
