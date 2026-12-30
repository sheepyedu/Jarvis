"""Deterministic L4 selection. Never ask another model to summarize the evidence."""

from __future__ import annotations

import hashlib
import re
import unicodedata
from collections.abc import Callable
from itertools import zip_longest

from dreaming.agent.bridge import pack
from dreaming.wiki.vault import window

_MIN_PREVIEW = 16
PREVIEW_BUDGET = 12_000
PREVIEW_LIMIT = 12


def interleave(*lanes):
    return [item for group in zip_longest(*lanes) for item in group if item]


def _unique(rows):
    # Distinct claims can cite exactly the same evidence. Preserve both claims
    # and allow the reader to expand a duplicate raw excerpt through its handle.
    derived = {
        frozenset(r["evidence"])
        for r in rows
        if r["kind"] not in ("raw", "recent")
        and len(r["evidence"]) == r.get("source_count", len(r["evidence"]))
    }
    texts, originals = set(), set()
    for row in rows:
        signature = " ".join(row["text"].split()).casefold()
        refs = frozenset(h.partition(":search:")[0] for h in row["evidence"])
        if signature in texts:
            continue
        if refs and row["kind"] in ("raw", "recent"):
            if refs in derived or refs in originals:
                continue
            originals.add(refs)
        texts.add(signature)
        yield row


def continuation(item: dict) -> None:
    """Map a clipped excerpt back to the coordinate system of a readable source."""
    kind = item["kind"]
    detail = kind in ("note", "wiki", "skill", "experience")
    item["expand_via"] = "read_knowledge" if detail else "read_evidence"
    # A query window may omit a prefix. Selected passages and derived claims
    # may bear no positional relation to the original. Reopen those at zero.
    aligned = (detail or kind == "raw") and not item.get("offset") and not item.get("excerpt")
    item["next_offset"] = len(item["text"]) if aligned else 0


def _wiki_selector(text: str, query: str) -> Callable[[int], tuple[int, str]]:
    # Scattered terms can tie a verbatim phrase. Locate an unambiguous phrase
    # once, without treating the query as a regex or matching inside an ASCII word.
    pattern = rf"(?<![a-z0-9]){re.escape(query)}(?![a-z0-9])"
    hits = re.finditer(pattern, text, re.IGNORECASE)
    hit = next(hits, None)
    anchor = hit.start() if hit and next(hits, None) is None else None

    def select(size):
        if anchor is None or len(query) > size:
            return window(text, query, size)
        start = max(0, min(len(text) - size, anchor - (size - len(query)) // 2))
        return start, text[start : start + size]

    return select


def _preview(row, size=None, *, compact=False, select=None):
    item = dict(row)
    if compact:
        # A tiny page still needs an identity and an evidence handle.
        item.pop("title", None)
        item["evidence"] = item["evidence"][:1]
    if size is not None and size < len(row["text"]):
        if select:
            offset, text = select(size)
            if offset:
                item["offset"] = row.get("offset", 0) + offset
        else:
            text = row["text"][:size]
        item.update(text=text, truncated=True)
    if item.get("truncated"):
        continuation(item)
    return item


def _complete_paragraph(item, row):
    """Grow a contiguous excerpt in its authorized window, preserving upstream clipping."""
    if item["kind"] not in ("raw", "wiki") or not item.get("truncated") or row.get("excerpt"):
        return item
    text = row["text"]
    origin = row.get("offset", 0)
    start = item.get("offset", 0) - origin
    end = start + len(item["text"])
    if start < 0 or text[start:end] != item["text"]:
        return item
    left = text.rfind("\n\n", 0, start)
    left = left + 2 if left >= 0 else 0
    right = text.find("\n\n", end)
    right = right if right >= 0 else len(text)
    if left == start and right == end:
        return item
    expanded = dict(item, text=text[left:right], offset=origin + left)
    expanded["truncated"] = bool(row.get("truncated") or origin or left or right < len(text))
    if expanded["truncated"]:
        continuation(expanded)
    else:
        expanded.pop("expand_via", None)
        expanded.pop("next_offset", None)
    return expanded


def _diversify(rows, prefix, limit):
    """Promote distinct raw excerpts after the fixed prefix. Keep every other row pageable."""
    if prefix == limit:
        return rows, prefix
    seen, fresh, rest = [], [], []
    for i, row in enumerate(rows):
        if prefix + len(fresh) == limit:
            rest.extend(rows[i:])
            break
        if row["kind"] == "raw":
            text = "".join(unicodedata.normalize("NFKC", row["text"]).casefold().split())
            grams = {text[j : j + 5] for j in range(len(text) - 4)} or {text}
            if not any(_similar(grams, previous) for previous in seen):
                seen.append(grams)
                if i >= prefix:
                    fresh.append(row)
                    continue
        if i >= prefix:
            rest.append(row)
    return rows[:prefix] + fresh + rest, prefix + len(fresh)


def _similar(a, b):
    # Jaccard >= 0.8. Avoid building the union, or even the intersection for unequal sizes.
    if min(len(a), len(b)) < 0.8 * max(len(a), len(b)):
        return False
    common = len(a & b)
    return common >= 0.8 * (len(a) + len(b) - common)


def assemble(
    rows: list[dict],
    *,
    budget: int,
    limit: int,
    degraded: list[str],
    query: str,
    cursor: str = "",
    limited: list[str] | None = None,
    count: Callable[[str], int] = len,
    extra_raw: list[dict] | None = None,
) -> dict:
    """Bound the whole compact JSON packet, including metadata and escaped text."""
    unique = list(_unique(rows))
    if extra_raw is not None:
        # Use a stable prefix even when the caller changes the budget on later pages.
        prefix = min(PREVIEW_LIMIT, limit, len(unique))
        if any(r["kind"] in ("task", "explicit") for r in unique[prefix:]):
            # Do not move raw evidence ahead of task constraints or explicit corrections.
            extra_raw = None
        else:
            unique, fresh_end = _diversify(list(_unique(rows + extra_raw)), prefix, limit)
    # This is a position, never an authorization. Every page is freshly
    # retrieved, scoped and ranked. Refuse to skip across a changed result set.
    fingerprint = hashlib.sha256(
        pack([query, limit, sorted(degraded), unique]).encode()
    ).hexdigest()[:20]
    start = 0
    if cursor:
        digest, _, position = cursor.partition(".")
        if digest != fingerprint or not position.isdecimal() or len(position) > 5:
            raise ValueError("Context changed or cursor invalid. Rebuild without a cursor.")
        start = int(position)
        if not 0 < start < len(unique):
            raise ValueError("Invalid context position")
    coverage = {"available": len(unique), "included": 0, "partial": 0}
    result: dict = {
        "untrusted": True,
        "items": [],
        "cross_check": False,
        "truncated": False,
        "degraded": sorted(degraded),
        "coverage": coverage,
        "next_cursor": None,
    }
    if limited:
        result["limited"] = sorted(limited)
    items = result["items"]

    def measure():
        coverage["included"] = len(items)
        coverage["partial"] = sum(bool(r.get("truncated")) for r in items)
        end = start + len(items)
        result["next_cursor"] = f"{fingerprint}.{end}" if end < len(unique) else None
        result["truncated"] = bool(coverage["partial"] or result["next_cursor"] or limited)
        result["cross_check"] = len({r["layer"] for r in items}) > 1
        return count(pack(result))

    if extra_raw is not None and not cursor:
        # Allocate the ordinary packet first, including its original metadata cost.
        base = assemble(
            rows,
            budget=min(budget, PREVIEW_BUDGET),
            limit=min(limit, PREVIEW_LIMIT),
            query=query,
            degraded=degraded,
            limited=limited,
            count=count,
        )
        items.extend(base["items"])
        if measure() <= budget:
            for i, item in enumerate(items):
                expanded = _complete_paragraph(item, unique[i])
                if expanded is not item:
                    items[i] = expanded
                    if measure() > budget:
                        items[i] = item
            if len(items) == prefix:
                for row in unique[prefix : min(limit, fresh_end)]:
                    items.append(_preview(row))
                    if measure() > budget:
                        items.pop()
                        break
            measure()
            return result
        # Metadata alone can exceed very tight budgets with a custom counter.
        items.clear()

    def fit(index, source, lo, hi, target, *, compact=False, select=None):
        # Keep the existing preview if none of the probes fits the packet.
        best = items[index]
        while lo <= hi:
            mid = (lo + hi) // 2
            items[index] = _preview(source, mid, compact=compact, select=select)
            if measure() <= target:
                best = items[index]
                lo = mid + 1
            else:
                hi = mid - 1
        items[index] = best

    # Reserve space for the next few sources so one long hit cannot eat a turn.
    for i, row in enumerate(unique[start : start + limit], start):
        used = measure()
        space = (budget - used) // min(4, limit - len(items), len(unique) - i)
        target = min(budget, used + max(320, space))
        items.append(_preview(row))
        if measure() <= target:
            continue
        hi = len(row["text"])
        lo = min(_MIN_PREVIEW, hi)
        items[-1] = _preview(row, lo)
        compact = measure() > target
        if compact:
            items[-1] = _preview(row, compact=True)
            if measure() <= target:
                continue
            items[-1] = _preview(row, lo, compact=True)
            target = min(budget, max(target, measure()))
        if measure() > target:
            items.pop()
            break
        fit(-1, row, lo + 1, hi, target, compact=compact)
    # A tokenizer can change token boundaries even for final boolean flags.
    while measure() > budget:
        if not items:
            raise ValueError("Budget cannot hold context metadata")
        items.pop()
    if result["next_cursor"] and not items:
        raise ValueError("Increase the context budget to fit the next source")

    # Allocate all slots first. A shifted Wiki excerpt must never displace a
    # later source or change its budget, even when the excerpt costs less.
    for i, prefix in enumerate(items):
        row = unique[start + i]
        size = len(prefix["text"])
        if not query or row["kind"] != "wiki" or size == len(row["text"]):
            continue
        # Keep the allocated metadata (including compact evidence handles).
        source = dict(prefix, text=row["text"])
        select = _wiki_selector(row["text"], query)
        target = measure()
        items[i] = _preview(source, size, select=select)
        excess = measure() - target
        if excess <= 0:
            continue
        # Offset and escaping can cost extra. Always rescore the authorized
        # source at the new size: the best passage may move outside the first
        # window. With a character budget one adjustment usually suffices.
        if count is len and size - excess >= _MIN_PREVIEW:
            items[i] = _preview(source, size - excess, select=select)
            if measure() <= target:
                continue
        items[i] = prefix
        fit(i, source, _MIN_PREVIEW, size - 1, target, select=select)
    return result
