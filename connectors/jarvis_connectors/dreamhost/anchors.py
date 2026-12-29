"""Literal amount navigation. A matching string does not prove the claim."""

import re
from collections import Counter

_NUMBER = re.compile(r"(?<![\d.])(?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d+)?(?!\d|\.\d)")
_CITE = re.compile(r"\[\s*\d+(?:\s*[,，、-]\s*\d+)*\s*\]|\bW\d+\b|§\d+")


def numbers(body):
    return _NUMBER.findall(_CITE.sub("", body))


def locate(page, chunks):
    wanted = list(dict.fromkeys(numbers(page.body)))
    matches = {x: [] for x in wanted}
    scores = Counter()
    for ref in page.citations:
        c = chunks[ref.key]
        seen = set()
        for m in _NUMBER.finditer(c.text):
            x = m.group()
            if x in matches and x not in seen:
                seen.add(x)
                matches[x].append((ref.key, c.source_spans[0][0] + m.start()))
    for hits in matches.values():
        for key, _ in hits:
            scores[key] += 1 / len(hits)
    # Preserve the full reference set. Prefer distinctive numbers in the 16-handle preview.
    ordered = sorted(page.citations, key=lambda r: -scores[r.key])
    return ordered, matches
