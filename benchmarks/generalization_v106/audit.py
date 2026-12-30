"""Public ledger checks and group tables. Runs on stock Python, without the private corpus."""

import argparse
import hashlib
import json
from collections import Counter
from pathlib import Path
from statistics import mean

HERE = Path(__file__).resolve().parent
LEDGER = HERE / "runs/generalization_v106.json"
QUADS = ("en_zh", "zh_zh", "en_en", "zh_en")
G2 = ("capital", "fund", "energy")


def data(path=LEDGER):
    return json.loads(path.read_text())


def audit(r):
    lock = data(HERE / "LOCK.json")
    assert r["kernel"] == lock["revision"] and r["zip"] == lock["zip_sha256"]
    assert (
        r["lock"]
        == hashlib.sha256(
            json.dumps(lock, ensure_ascii=False, sort_keys=True).encode()
        ).hexdigest()
    )
    for n, h in {**lock["scripts"], **r["scripts"]}.items():
        assert hashlib.sha256((HERE / n).read_bytes()).hexdigest() == h, n
    jobs = lock["design"]["jobs"]
    seen = set()
    n = 0
    reviewed = Counter()
    for row in r["runs"]:
        job = "_".join(row[key] for key in ("case", "track", "route", "arm"))
        wave = row["wave"]
        assert (job, wave) not in seen
        seen.add((job, wave))
        assert set(row["summary"]) == set(jobs[job][wave - 1])
        series = row["questions"]
        assert [q["id"] for q in series] == list(
            range(1, r["sets"][row["case"]]["questions"] + 1)
        )
        w = row["writer"]
        if "calls" in w:
            assert w["calls"] <= 48 and w["charged"] <= 355000
            assert w["coverage"] <= r["sets"][row["case"]]["characters"]
            assert w["cited"] == sum(
                bool(q["write"]["memory"]) and all(q["write"]["memory"]) for q in series
            )
        for mode, col in row["summary"].items():
            ans = [q["answers"][mode] for q in series]
            assert len(ans) == col["n"]
            n += len(ans)
            ready = [a for a in ans if "missing" not in a]
            assert len(ready) == col["produced"]
            assert all(a["input_memory"] <= int(mode[1:]) * 1000 for a in ready)
            assert sum(a["strict"] for a in ready) == col["strict"]
            if mode[0] == "P":
                assert not any(a["usage"]["tools"] or any(a["pulled"]) for a in ready)
            for j in ("astra", "ds"):
                reviews = [a[j] for a in ready if j in a]
                assert len(reviews) == col[j]["judged"]
                reviewed[j] += len(reviews)
                for u in reviews:
                    assert 0 <= u["raw"] <= 1 and u["score"] == (
                        min(u["raw"], 0.25) if u["fatal"] != "none" else u["raw"]
                    )
                assert sum(u["fatal"] != "none" for u in reviews) == col[j]["fatal"]
                for k in ("score", "raw"):
                    assert round(sum(u[k] for u in reviews) / len(ans), 5) == col[j][k]
    assert seen == {(k, n + 1) for k, v in jobs.items() for n in range(len(v))}
    assert n == 652 == r["total"]["n"]
    assert all(reviewed[j] == r["total"][j]["judged"] for j in ("astra", "ds"))
    assert r["mechanism"]["novelty"]["unique_raw"] == 450
    print("verified", n, "planned responses", dict(reviewed))


def select(r, groups=None, track=None, arm="base", w=1, kind=None):
    for row in r["runs"]:
        if groups and row["case"] not in groups:
            continue
        if track and row["track"] != track:
            continue
        if arm and row["arm"] != arm:
            continue
        if w and row["wave"] != w:
            continue
        for q in row["questions"]:
            if kind and q["kind"] != kind:
                continue
            yield q


def summary(qs, mode):
    entries = [q["answers"][mode] for q in qs if mode in q["answers"]]
    n = len(entries)
    if not n:
        return []
    ready = [a for a in entries if not a.get("missing")]
    both = [a for a in ready if "astra" in a and "ds" in a]
    cells = [
        n,
        sum(a["strict"] for a in ready),
        sum(a["usage"]["tools"] > 0 for a in ready),
    ]
    for j in ["astra", "ds"]:
        reviews = [a[j] for a in ready if j in a]
        cells.extend(
            [
                round(sum(v["score"] for v in reviews) / n, 3),
                sum(v["fatal"] != "none" for v in reviews),
            ]
        )
    cells.extend(
        [
            len(both),
            sum(
                a["astra"]["fatal"] != "none" and a["ds"]["fatal"] != "none"
                for a in both
            ),
        ]
    )
    return cells


def comparison(qs):
    xs = [q["write"] for q in qs]
    n = len(xs)

    def full(x, k):
        return bool(x.get(k)) and all(x[k])

    gap = [q for q in qs if not full(q["write"], "memory")]

    def hybrid(q):
        return q["answers"].get("H24") or q["answers"].get("H8", {})

    return [
        n,
        sum(full(x, "initial") for x in xs),
        sum(full(x, "covered") for x in xs),
        sum(full(x, "memory") for x in xs),
        sum(full(x, "memory") and full(x, "retained") for x in xs),
        len(gap),
        sum(full(hybrid(q), "pulled") for q in gap),
        sum(full(hybrid(q), "pulled") and hybrid(q).get("strict", 0) for q in gap),
    ]


def tables(r):
    print(
        "case track arm wave mode n strict tools A_cap A_fatal DS_cap DS_fatal both_scored both_fatal"
    )
    for row in r["runs"]:
        for mode in row["summary"]:
            print(
                *(row[k] for k in ("case", "track", "arm", "wave")),
                mode,
                *summary(row["questions"], mode),
            )
    print("G2 total")
    for tr in ("A", "B+"):
        for m in ("H24", "P24", "P8"):
            print(tr, m, *summary(list(select(r, G2, tr)), m))
    print("case track n initial read cite kept gap pull strict_rescue")
    for tr in ("A", "B+"):
        for s in QUADS:
            print(s, tr, *comparison(list(select(r, [s], tr))))
        for kind in ("native", "standalone", "buried"):
            print(kind, tr, *comparison(list(select(r, ["tier"], tr, kind=kind))))
    for tr in ("A", "B+", "B-", None):
        pairs = [
            v
            for q in select(r, track=tr, arm=None, w=None)
            for v in q["answers"].values()
            if "astra" in v and "ds" in v
        ]
        print(
            "review pairs",
            tr,
            len(pairs),
            Counter(
                (int(a["astra"]["fatal"] != "none"), int(a["ds"]["fatal"] != "none"))
                for a in pairs
            ),
            "MAE",
            round(mean(abs(a["astra"]["score"] - a["ds"]["score"]) for a in pairs), 4)
            if pairs
            else None,
        )


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--preview", type=Path)
    options = parser.parse_args()
    if options.preview:
        report = data(options.preview)
    else:
        report = data()
        audit(report)
    tables(report)
