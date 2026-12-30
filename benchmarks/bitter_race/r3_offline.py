"""R2 artifact audit: separate strata, measure represented windows, replay source withdrawals."""

import json
import sqlite3
from collections import Counter, defaultdict
from contextlib import closing
from statistics import mean, median
from types import SimpleNamespace

from ablate import hit
from freeze import load, save
from judge_wire import require
from r2 import MAIN, OLD, REAL, TRACKS, budget, exam_for
from r3 import BASE
from r3_legacy import LAST, PREVIOUS, earlier, original

DEST = BASE / "offline.json"


def connect(folder):
    return sqlite3.connect(
        (folder / "project.sqlite").as_uri() + "?mode=ro&immutable=1", uri=True
    )


def geometry(n):
    from dreamlite.catalog import catalogue

    folder = earlier("A", n)
    with closing(exam_for(n)) as exam, closing(connect(folder)) as db:
        ids = set(range(1, len(exam.paths) + 1))
        rows, lookup, lengths, heads = catalogue(
            SimpleNamespace(db=db), ids, int(0.49 * budget(n)["reads"])
        )
        w = load(folder / "write.json")
        require(len(rows) == w["previews"] and w["headlines"] == heads)
        peaks = list(lookup.values())[heads:]
        coords = [x for x in exam.coordinates if x[1]]
        require(len(coords) == 20 and len(peaks) == 160)
        by_doc = {d: (a, b) for d, a, b in coords}
        center = sum(any(d == k and a <= p < b for k, p in peaks) for d, a, b in coords)
        overlap = sum(
            any(d == k and a < p + 105 and b > p - 85 for k, p in peaks)
            for d, a, b in coords
        )
        embedded = [exam.gold(pin["evidence"])[0] in by_doc for pin in exam.needles]
        masks = {
            t: [
                sum(
                    v
                    for v, m in zip(
                        LAST["main"][t][n]["write"]["needles"], embedded, strict=True
                    )
                    if m == kind
                )
                for kind in (False, True)
            ]
            for t in TRACKS
        }
        total = sum(lengths.values())
        return {
            "documents": len(ids),
            "chars": total,
            "share": 355000 / total,
            "peaks": len(peaks),
            "embedded_docs": len(coords),
            "center": center,
            "overlap": overlap,
            "strata": [len(embedded) - sum(embedded), sum(embedded)],
            "hits": masks,
            "reversal_touched": sum(
                any(d == k for k, p in peaks)
                for d, _, _, _ in [q["evidence"][0] for q in exam.bank[26:]]
            ),
        }


def pipeline(w, e, idx):
    doc, left, right = e.gold(e.needles[idx - 1]["evidence"])
    intervals = w["intervals"]
    first = intervals[: w["initial_intervals"]]

    def locate(windows):
        return [
            any(d == doc for d, _, _ in windows),
            hit([(doc, left, right)], windows)[0],
        ]

    out = {
        "first": locate(first),
        "after": locate(intervals),
        "published": w["needles"][idx - 1],
    }
    if "nominations" in w:
        out.update(
            nominated=any(d == doc for d, _ in w["nominations"]),
            admitted=any(d == doc for d, _ in w["admitted"]),
        )
    return out


def impact(db):
    from dreamlite.store import DDL, Store

    # Replay actual R2 revoke against a scratch, in-memory projection. Body values and
    # titles are irrelevant to the deletion predicate, so do not copy private text.
    ids = [x[0] for x in db.execute("SELECT id FROM docs")]
    records = list(
        db.execute("SELECT id,spans,dependencies FROM memory WHERE body IS NOT NULL")
    )
    require(
        not any(
            db.execute("SELECT 1 FROM " + k).fetchone()
            for k in ("pointers", "retired", "replaced", "repair")
        )
    )
    require(
        len(records)
        == db.execute("SELECT count(distinct slot) FROM memory").fetchone()[0]
    )
    deps = defaultdict(set)
    direct = defaultdict(set)
    for k, spans, dependencies in records:
        for d in json.loads(dependencies):
            deps[d].add(k)
        for d, _, _ in json.loads(spans):
            direct[d].add(k)
    require(all(src in ids and entries <= deps[src] for src, entries in direct.items()))
    scratch = Store.__new__(Store)
    scratch.db = con = sqlite3.connect(":memory:")
    scratch.owner = ("projection", "scratch")
    con.executescript(DDL)
    con.execute("INSERT INTO authority VALUES(?,?,0)", scratch.owner)
    con.executemany("INSERT INTO docs(id) VALUES(?)", [(d,) for d in ids])
    con.executemany(
        "INSERT INTO memory(id,slot,version,body,spans,dependencies) VALUES(?,lower(hex(randomblob(10))),1,'ok',?,?)",
        records,
    )
    con.commit()
    snapshot = con.serialize()
    distribution = Counter()
    # Never-read sources have no incoming dependencies and cannot affect any row.
    for src in deps:
        con.deserialize(snapshot)
        scratch.revoke(src)
        gone = {r[0] for r in con.execute("SELECT id FROM memory WHERE body IS NULL")}
        require(gone == deps[src])
        independent = len(records) - len(direct[src])
        distribution[len(direct[src]), len(gone - direct[src]), independent] += 1
    con.close()
    return {
        "sources": len(ids),
        "exposed": len(deps),
        "entries": len(records),
        "histogram": [[*k, v] for k, v in sorted(distribution.items())],
    }


def describe(results):
    values = []
    direct = []
    all_sources = 0
    exact = 0
    for row in results:
        all_sources += row["sources"]
        exact += row["sources"] - row["exposed"]
        for cited, lost, total, count in row["histogram"]:
            require(total > 0)
            values.extend([lost / total] * count)
            if cited:
                direct.extend([lost / total] * count)
            if not lost:
                exact += count

    def stats(seq):
        seq = sorted(seq)
        return {
            "n": len(seq),
            "mean": mean(seq),
            "median": median(seq),
            "p95": seq[(len(seq) * 95 - 1) // 100],
            "max": max(seq),
        }

    return {
        "sources": all_sources,
        "no_loss": exact,
        "exposed": stats(values),
        "cited": stats(direct),
        "all": stats(values + [0] * (all_sources - len(values))),
    }


def audit():
    output = {"rev": PREVIOUS, "geometry": {}, "impact": {}, "funnel": {}}
    for n in REAL:
        output["geometry"][n] = geometry(n)
        print(n, output["geometry"][n], flush=True)
    for t in TRACKS:
        for n in (*MAIN, *OLD, *REAL):
            for i in range(3 if n in ("S5_S6", "pool_XL") else 1):
                path = earlier(t, n, i)
                name = f"{t}/{n}/{i}"
                with closing(connect(path)) as db:
                    output["impact"][name] = impact(db)
                if n in MAIN:
                    with closing(exam_for(n)) as exam:
                        w = load(path / "write.json")
                        output["funnel"][name] = {
                            str(j): pipeline(w, exam, j) for j in (4, 7)
                        }
        print(t, "verified", flush=True)
    require(len(output["impact"]) == 60)
    output["aggregate"] = describe(output["impact"].values())
    print(output["aggregate"])
    if not DEST.exists():
        save(DEST, output)
    require(load(DEST) == output)


if __name__ == "__main__":
    with original():
        audit()
