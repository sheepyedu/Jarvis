"""Canonical result reconstruction. The only evidence expansion is in protocol.package."""

from math import ceil
from statistics import mean, median

from freeze import CACHE, digest, load
from judge_wire import pack, require
from protocol import deterministic, needles, package


def copy_rates(exam, memories):
    """Exact union of memory characters in >=16-character contiguous L1 matches."""
    import ahocorasick

    seq = [e.get("title", "") + "\n" + e["text"] for e in memories]
    automaton = ahocorasick.Automaton()
    for text in seq:
        for i in range(len(text) - 15):
            key = text[i : i + 16]
            automaton.add_word(key, key)
    if not automaton:
        return [0, sum(map(len, seq))]
    automaton.make_automaton()
    matches = set()
    for _, _, text in exam.documents():
        matches.update(k for _, k in automaton.iter(text))
    overlap = 0
    for text in seq:
        last = 0
        for i in range(len(text) - 15):
            if text[i : i + 16] in matches:
                overlap += i + 16 - max(i, last)
                last = i + 16
    return [overlap, sum(map(len, seq))]


def counters(events):
    # Already normalized by provider: one vector per request, never an intermediate cumulative update.
    keys = (
        "uncached",
        "cached",
        "output",
        "reasoning",
        "rounds",
        "tools",
        "failures",
        "truncated",
        "replayed",
        "thinking_messages",
    )
    return {k: sum(e.get(k, 0) for e in events) for k in keys}


def raw_baseline(exam, kind, limit):
    """Explicit noncompeting controls. Never supply selector information to the reader."""
    if kind == "oracle":
        paths = load(CACHE / "selection.json")["core"]
        chosen = [exam.numbers[p] for p in paths]
    else:
        require(kind == "smallest")
        chosen = [
            n
            for _, n in sorted(
                (len(t), n)
                for n, _, t in exam.documents()
                if not t.startswith("[UNPARSED_VISUAL_PAGES]")
            )
        ]
    rows = []
    for d in chosen:
        text = exam.text(d)
        entry = {
            "id": "M" + str(len(rows) + 1),
            "title": "",
            "text": text,
            "spans": [[d, 0, len(text)]],
        }
        if len(pack(rows + [entry])) > limit:
            break
        rows.append(entry)
    require(kind != "oracle" or len(rows) == 30)
    return rows


def frozen_response(exam, group, mode, i, spans, mem):
    path = group / mode / f"{i:02}.json"
    item = load(path)
    packets = (
        load(path.with_suffix(".packets")) if mode == "hybrid" else [{"items": mem}]
    )
    seen = []
    handles = []
    for packet in packets:
        for r in [packet, *packet.get("items", [])]:
            handles += r.get("evidence", [])
            if r.get("text") and r.get("id") in spans:
                seen.append(
                    {
                        "id": r["id"],
                        "text": r["text"],
                        "spans": [
                            [exam.numbers[p], l, h] for p, l, h in spans[r["id"]]
                        ],
                    }
                )
    return {
        "answer": item["answer"],
        "shown": seen,
        "legacy_handles": handles,
        "seconds": item["seconds"],
        "events": [
            {
                "uncached": item["input"] - item["cached"],
                "cached": item["cached"],
                "output": item["tokens"] - item["input"],
                "tools": item["tools"],
                "rounds": item["rounds"],
            }
        ],
    }


def aggregate(exam, path, mode, key, lock):
    details = []
    for i, q in enumerate(exam.bank):
        rowpath = path / mode / f"{i:02}.json"
        row = load(rowpath)
        require(row["key"] == digest([key, mode, q["question"], i]))
        bundle = package(exam, i, row)
        trace = bundle["citation_audit"]
        result = {
            "det": deterministic(row["answer"], q),
            "trace": trace,
            "seconds": row["seconds"],
            "usage": counters(row["events"]),
            "memory_chars": row.get("memory_chars"),
            "answer_hash": digest(rowpath),
        }
        for referee in ("DS", "Astra"):
            verdict = load(rowpath.parent / referee / rowpath.name)
            require(verdict["key"] == digest([lock, referee, digest(rowpath), bundle]))
            result[referee] = {
                k: verdict[k] for k in ("uncapped", "capped", "code", "attempts")
            }
            require(
                verdict["capped"]
                == (
                    min(verdict["uncapped"], 0.25)
                    if verdict["code"] != "none"
                    else verdict["uncapped"]
                )
            )
        details.append(result)

    def stats(rows):
        seconds = [x["seconds"] for x in rows]
        result = {
            "n": len(rows),
            "det": mean(x["det"] for x in rows),
            "traceable": sum(x["trace"]["grounded"] for x in rows),
            "invalid": sum(x["trace"]["total"] - x["trace"]["valid"] for x in rows),
            "seconds": sum(seconds),
            "median_s": median(seconds),
            "p95_s": sorted(seconds)[ceil(0.95 * len(rows)) - 1],
            "usage": counters([x["usage"] for x in rows]),
        }
        for judge in ("DS", "Astra"):
            result[judge] = {
                k: mean(x[judge][k] for x in rows) for k in ("uncapped", "capped")
            }
            result[judge]["fatal"] = sum(x[judge]["code"] != "none" for x in rows)
        return result

    result = stats(details)
    if exam.name == "S5_S6":
        result["native15"] = stats(details[:8] + details[9:])
    return dict(result, rows=details)


def summary(exam, path, lock):
    w = load(path / "write.json")
    mem = load(path / "memory.json")
    require(
        digest(mem) == w["memory_sha256"]
        and w["lock"] == lock
        and w["template"] == digest(exam.paths)
    )
    require(needles(exam, mem) == w["needles"])
    return {
        "write": w,
        **{mode: aggregate(exam, path, mode, w["key"], lock) for mode in w["modes"]},
    }
