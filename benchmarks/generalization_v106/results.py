"""Recompute the public, text-free ledger. No model calls, no output strings from answers."""

import argparse
import re
import sqlite3
from collections import Counter, defaultdict
from contextlib import closing
from statistics import median

from campaign import paths
from dreamlite.catalog import linked
from dreamlite.store import Store, pack
from exam import (
    HERE,
    HOME,
    REV,
    SETS,
    ZIP,
    digest,
    load,
    save,
    sha,
)
from publish import scope
from rules import (
    REF,
    atoms,
    covers,
    deterministic,
    folder,
    grid,
    hit_metrics,
    modes,
    verdict,
    waves,
)
from seal import verify

LEDGER = HERE / "runs/generalization_v106.json"


def cnt(flags):
    return sum(bool(v) for v in flags)


def fraction(a, b):
    return round(a / b, 5) if b else None


def across(items):
    ranges = defaultdict(list)
    for d, a, b in items:
        ranges[d].append((a, b))
    size = 0
    for v in ranges.values():
        end = 0
        for a, b in sorted(v):
            size += max(0, b - max(end, a))
            end = max(end, b)
    return size


def sum_usage(events):
    return {
        k: sum(e.get(k, 0) for e in events)
        for k in (
            "uncached",
            "cached",
            "output",
            "reasoning",
            "truncated",
            "tools",
            "failures",
        )
    }


def stamp_review(dest):
    data = load(dest)
    decision = verdict(data["raw_output"])
    assert all(data[k] == v for k, v in decision.items())
    usage = data["usage"]
    assert usage
    if isinstance(usage[0], dict):
        assert usage[-1]["effort"] == "high" and usage[-1]["thinking"]
        numbers = sum_usage(usage)
    else:
        numbers = {
            k: sum(u[i] for u in usage)
            for i, k in enumerate(("input", "cached", "output"))
        }
    return dict(decision, retries=len(data["errors"]), usage=numbers, digest=sha(dest))


def audit_window(result, task):
    """Replay the frozen packet envelope. These flags never alter the judges."""
    ids = set(REF.findall(result["answer"]))
    cited = [e for e in result["shown"] if e["id"] in ids]
    retained = []
    displayed = []
    for e in cited[:12]:
        direct = e["id"].startswith("D")
        for n, a, b in e["spans"][: 1 if direct else 2]:
            parts = [[n, a, b]] if b - a <= 1900 else [[n, a, a + 940], [n, b - 940, b]]
            retained.extend(parts)
            if direct:
                displayed.extend(parts)
    return {
        "packet_cited": [int(covers(retained, g)) for g in task["evidence"]],
        "packet_direct": [int(covers(displayed, g)) for g in task["evidence"]],
        "abbreviated": len(cited) > 12
        or any(
            len(item["text"]) > 1900
            or len(item["spans"]) > 2
            or any(b - a > 1900 for n, a, b in item["spans"])
            for item in cited
        ),
    }


def inspect_answer(job, w, mode, i, t, db, partial=False):
    file, a, b = paths(job, w, mode, i)
    if not file.exists():
        if not partial:
            assert (
                file.with_suffix(".failed").exists()
                or not (folder(job) / f"wave{w}.json").exists()
                or (file.parent / "memory.failed").exists()
            )
        return {"missing": True}
    result = load(file)
    assert result["memory_chars"] <= int(mode[1:]) * 1000
    shown = result["shown"]
    for e in shown:
        if e["id"].startswith("D"):
            ((n, l, r),) = e["spans"]
            source = db.execute(
                "SELECT substr(body,?,?) FROM docs WHERE id=?", (l + 1, r - l, n)
            ).fetchone()[0]
            assert source == e["text"]
    data = deterministic(t, result)
    data.update(audit_window(result, t))
    # Post-hoc visibility audit only. Do not change any locked metric.
    data["scope_language"] = bool(
        re.search(r"可见|所见|所给|现有|所提供|已提供|当前|给定", result["answer"])
    )
    data["missing_echo"] = bool(t.get("missing") and t["missing"] in result["answer"])
    batch = re.search(r"RX\d{6}", t["question"])
    if batch:
        data["batch_key_shown"] = any(
            batch[0] in e["text"] or batch[0] in e.get("title", "") for e in shown
        )
    data["denial_language"] = bool(
        re.search(
            r"不足|无法|未(披露|列明|提供|载|见|找到|显示|包含|给出|能|提及)|不(能|足|含|确定|可|详)|缺(乏|失|少)|没有|无从",
            result["answer"],
        )
    )
    data["text_visible"] = atoms("\n".join(e["text"] for e in shown), t)
    data["initial_visible"] = atoms(
        "\n".join(e["text"] for e in shown if e["id"].startswith("M")), t
    )
    if mode.startswith("P"):
        assert not any(e["id"].startswith("D") for e in shown)
        assert not any(e.get("tools") for e in result["events"])
    for key, f in [("astra", a), ("ds", b)]:
        if f.exists():
            data[key] = stamp_review(f)
        elif not partial:
            assert f.with_suffix(".failed").exists()
    data.update(
        time_s=round(result["elapsed"], 3),
        input_memory=result["memory_chars"],
        shown_count=len(shown),
        answer_chars=len(result["answer"]),
        usage=sum_usage(result["events"]),
        digest=sha(file),
    )
    return data


def aggregate(details):
    ready = [r for r in details if "missing" not in r]
    n = len(details)
    out = {
        "n": n,
        "produced": len(ready),
        "strict": sum(r["strict"] for r in ready),
        "valid": cnt(r["valid"] for r in ready),
        "tools": cnt(r["usage"]["tools"] for r in ready),
        "median_s": median(r["time_s"] for r in ready) if ready else None,
    }
    for metric in ("atoms", "cited", "raw_cited", "pulled", "shown"):
        out[metric] = [
            sum(map(sum, (r[metric] for r in ready))),
            sum(len(r[metric]) for r in ready),
        ]
    for key in ("astra", "ds"):
        reviews = [r[key] for r in ready if key in r]
        out[key] = dict(
            judged=len(reviews),
            raw=fraction(sum(x["raw"] for x in reviews), n),
            score=fraction(sum(x["score"] for x in reviews), n),
            fatal=cnt(x["fatal"] != "none" for x in reviews),
        )
    return out


def host_extra(job, w, state):
    if job[2] == "zip":
        public = {
            k: v
            for k, v in state.items()
            if k
            in (
                "before",
                "clean",
                "clean_after",
                "expired",
                "independent",
                "new_day_visible",
                "private",
                "queued",
                "readonly",
                "receipts",
                "regrant",
                "removed_pages",
                "restored_sources",
                "stale_day_visible",
                "visual",
            )
        }
        public["waves"] = [
            {
                k: v
                for k, v in step.items()
                if k
                in (
                    "calls",
                    "elapsed_ms",
                    "charged",
                    "tokens",
                    "pages",
                    "pending",
                    "status",
                    "gain",
                )
            }
            for step in state["waves"]
        ]
        return public
    if job[0] in ("mixed", "long"):
        file = folder(job) / f"r6-{w}.json"
        if file.exists():
            return load(file)
    return {}


def native_extra(job, state, bank, entries):
    st = state["stats"]
    before = st["intervals"][: st["initial_intervals"]]
    nominations = set(tuple(p) for p in st["nominations"])
    selected = set(tuple(p) for p in st["admitted"])
    initial = [e for e in entries if all(covers(before, s) for s in e["spans"])]
    ids = {p[0] for p in selected}
    rank = {}
    if initial:
        with closing(Store(folder(job) / "store.sqlite", scope(job))) as store:
            sources = {x[0] for x in store.db.execute("select id from docs")}
            rank = {
                key: j
                for j, (key, _) in enumerate(linked(store, initial, ids, sources), 1)
            }
    rows = []
    for task in bank:
        spans = task["evidence"]

        def near(points):
            return [
                int(
                    any(n == i and max(0, p - 80) < b and a < p + 82 for n, p in points)
                )
                for i, a, b in spans
            ]

        rows.append(
            dict(
                nominated=near(nominations),
                admitted=near(selected),
                initial=[int(covers(before, x)) for x in spans],
                linked=[rank.get(n) for n, a, b in spans],
            )
        )
    return rows


def visible(job, w, data):
    p = folder(job) / f"w{w}" / "memory.json"
    if p.exists():
        return load(p)
    if job[2] == "native":
        with closing(Store(folder(job) / "store.sqlite", scope(job))) as store:
            return list(store.context().values())
    import asyncio

    from jarvis_connectors.dreamhost.ledger import Project
    from jarvis_connectors.dreamhost.lite import native_reader

    project = Project(folder(job) / str(w), data["key"])
    snap = asyncio.run(project.snapshot(pinned=True, external=True))
    reader = native_reader(snap)
    with closing(reader.view.store):
        return list(reader.known.values())


def writer(job, w, data, bank, entries):
    st = data.get("stats", {})
    intervals = data["intervals"]
    charged = st.get("charged", sum(e["charged"] for e in data.get("waves", [])))
    calls = (
        st.get("calls", len(st.get("sends", [])))
        if st
        else sum(e["calls"] for e in data["waves"])
    )
    assert charged <= 355000 and calls <= 48
    usage = sum_usage(st.get("events", []))
    tokens = st.get(
        "tokens",
        sum(e["tokens"] for e in data.get("waves", []))
        or sum(usage[k] for k in ("cached", "uncached", "output")),
    )
    status = (
        st["status"]
        if st
        else "published"
        if all(e["status"] == "published" for e in data["waves"])
        else "partial"
    )
    metrics = dict(
        status=status,
        pages=data["pages"],
        memory_chars=len(pack(entries)),
        body_chars=sum(len(i["text"]) for i in entries),
        unique_receipt_sets=len(
            {tuple(sorted(tuple(s) for s in e["spans"])) for e in entries}
        ),
        coverage_hash=digest(sorted(intervals)),
        new_coverage=st.get("gain"),
        charged=charged,
        calls=calls,
        tokens=tokens,
        wall_s=round(
            data.get("wall", sum(e["wall"] for e in data.get("waves", []))), 3
        ),
        coverage=across(intervals),
        digest=digest(data),
        extra=host_extra(job, w, data),
    )
    if job[2] == "native":
        metrics.update(
            usage=usage,
            roles=dict(Counter(x[0] for x in st["sends"])),
            admitted=st["selected"],
            nominees=st["shortlisted"],
            exhausted=st["exhausted"],
        )
    elif job[2] == "host":
        metrics.update(
            ingest_s=round(data["ingest_s"], 3),
            roles=dict(Counter(e["tool"] for e in data["events"] if "tool" in e)),
        )
    checks = hit_metrics(bank, entries, intervals)
    touched = {n for n, _, _ in intervals}
    targets = {n for task in bank for n, _, _ in task["evidence"]}
    metrics.update(files=len(touched), target_files=len(touched & targets))
    for task, row in zip(bank, checks, strict=True):
        row["source_touched"] = [int(n in touched) for n, _, _ in task["evidence"]]
        row["overlap"] = [
            int(any(n == k and a < end and start < b for k, start, end in intervals))
            for n, a, b in task["evidence"]
        ]
    if job[2] == "native":
        for row, extra in zip(
            checks, native_extra(job, data, bank, entries), strict=True
        ):
            row.update(extra)
    metrics.update(
        positive=cnt(r["memory"] for r in checks),
        seen=cnt(r["covered"] and all(r["covered"]) for r in checks),
        cited=cnt(r["memory"] and all(r["memory"]) for r in checks),
        retained=cnt(
            r["memory"] and all(r["memory"]) and r["retained"] and all(r["retained"])
            for r in checks
        ),
    )
    return metrics, checks


def make(partial=False):
    result = {
        "kernel": REV,
        "zip": ZIP,
        "lock": verify(),
        "mechanism": load(HOME / "mechanism.json"),
        "sets": {},
        "runs": [],
        "scripts": {x.name: sha(x) for x in HERE.glob("*.py")},
    }
    for s in SETS:
        d = load(HOME / s / "docs.json")
        bank = load(HOME / s / "bank.json")
        summary = dict(
            documents=len(d["sizes"]),
            characters=sum(d["sizes"]),
            questions=len(bank),
            positive_files=len(d["labels"]),
            auc=d["auc"],
            formats=d.get("formats"),
        )
        if s in SETS[5:10]:
            summary["shifts"] = load(HOME / s / "shifts.json")
        result["sets"][s] = summary
    allrows = []
    for job in grid():
        s, track, route, arm = job
        bank = load(HOME / s / "bank.json")
        for w in waves(job):
            root = folder(job)
            src = root / f"wave{w}.json"
            if not src.exists() and partial:
                continue
            results = dict(
                case=s,
                track=track,
                route=route,
                arm=arm,
                wave=w,
                questions=[],
                summary={},
            )
            if not src.exists():
                results["writer"] = {"status": load(root / "end.json")["status"]}
                checks = [{} for _ in bank]
            else:
                data = load(src)
                memory = visible(job, w, data)
                results["writer"], checks = writer(job, w, data, bank, memory)
                if not partial and s in ("mixed", "long"):
                    assert results["writer"]["extra"]
            with closing(sqlite3.connect(HOME / s / "corpus.db")) as db:
                for i, t in enumerate(bank):
                    item = dict(
                        id=i + 1,
                        kind=t["kind"],
                        pair=t.get("pair"),
                        write=checks[i],
                        answers={},
                    )
                    for mode in modes(job, w):
                        x = inspect_answer(job, w, mode, i, t, db, partial)
                        item["answers"][mode] = x
                        allrows.append(x)
                    results["questions"].append(item)
            for mode in modes(job, w):
                results["summary"][mode] = aggregate(
                    [item["answers"][mode] for item in results["questions"]]
                )
            result["runs"].append(results)
    result["total"] = aggregate(allrows)
    return result


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("--preview", action="store_true")
    args = p.parse_args()
    report = make(args.preview)
    save(HOME / "preview.json" if args.preview else LEDGER, report)
    print(report["total"])
