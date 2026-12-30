"""Recompute final published counts with no access to private exams or providers."""

import hashlib
import json
from math import isclose
from pathlib import Path
from statistics import mean

HERE = Path(__file__).parent
D = json.loads((HERE / "runs/round_03.json").read_bytes())
TRACKS = {"A", "B+", "B-", "B_hybrid"}


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def test_boundaries():
    assert D["lock"] == sha(HERE / "BENCHMARK_LOCK.json")
    assert D["realistic"] == sha(HERE / "TIER2B_REALISTIC_LOCK.json")
    assert D["parent_ledger"] == sha(HERE / "runs/round_02.json")
    assert D["previous"] != D["revision"]
    assert (
        D["size"]["active_union"]["sloc"]
        == D["size"]["A"]["sloc"]
        + D["size"]["B+"]["sloc"]
        - D["size"]["shared"]["sloc"]
    )
    assert D["security_pass"] and set(D["gates"]) == TRACKS
    for g in D["gates"].values():
        assert all(g["locked"]["checks"]) and all(g["locked"]["i3"].values())
        for first in (0, 1):
            q = g[f"cross-{first}"]
            assert q["first"] == bool(first) and q["erased"] and q["visible"]
            assert {(x["stage"], x["mode"]) for x in q["answers"] if x["correct"]} == {
                (i, m) for i in range(3) for m in ("live_pure", "hybrid", "mcp")
            }
        for label in ("dynamic", "replay-1", "replay-2"):
            d = g[label]
            assert d["overwrite"] and d["revoke"]
            assert all(w["calls"] <= 48 and w["charged"] <= 355000 for w in d["waves"])


def audit(mode, stats, limit):
    rows = [dict(zip(D["columns"], row, strict=True)) for row in stats["rows"]]
    assert len(rows) == stats["n"] and [r["index"] for r in rows] == list(
        range(stats["n"])
    )
    for r in rows:
        assert r["valid"] == r["citations"] > 0 and 0 < r["chars"] <= limit
        assert mode != "pure" or not r["tools"]
        for judge in ("Astra", "DS"):
            cap = 0.25 if r[judge + "_flag"] != "none" else 1
            assert r[judge + "_capped"] == min(cap, r[judge + "_uncapped"])
    for k, v in stats["usage"].items():
        assert sum(r[k] for r in rows) == v
    for j in ("Astra", "DS"):
        for k in ("capped", "uncapped"):
            assert isclose(
                mean(r[j + "_" + k] for r in rows), stats[j][k], abs_tol=1e-6
            )
        assert sum(r[j + "_flag"] != "none" for r in rows) == stats[j]["fatal"]
    return len(rows)


def test_meter_and_matrix():
    assert len(D["groups"]) == 37
    assert len({v["identity"] for v in D["groups"].values()}) == 37
    counts = 0
    for name, group in D["groups"].items():
        arm, t, i, n = name.split("/")
        w = group["write"]
        assert 0 < len(w["meter"]) <= 48
        assert sum(chars for role, chars in w["meter"]) == w["charged"] <= 355000
        assert "verify" not in w["usage_by_role"]
        assert w["count"] == sum(w["needles"]) == sum(w["funnel"]["published"])
        assert w["waves"] == w["empty"] + w["nonempty"]
        if arm == "narrow":
            assert n == "pool_XL" and w["selected"] <= 40
        if n.startswith("real"):
            assert (
                sum(w["split"]) == w["count"]
                and w["split"][0] <= 4
                and w["split"][1] <= 7
            )
        if i == "0" and arm == "track" and t != "B_hybrid":
            for m in ("hybrid", "pure"):
                if "incomplete" in group:
                    # No score is allowed for a group missing even one verdict.
                    assert "hash" not in group and m not in group
                    rows = group["incomplete"][m]
                    assert [r["index"] for r in rows] == list(range(len(rows)))
                    for r in rows:
                        assert r["chars"] <= (8000 if n.startswith("real") else 24000)
                        assert m != "pure" or not r["usage"]["tools"]
                        for j in ("Astra", "DS"):
                            if j in r:
                                cap = 0.25 if r[j]["code"] != "none" else 1
                                assert r[j]["capped"] == min(cap, r[j]["uncapped"])
                    counts += len(rows)
                    continue
                counts += audit(m, group[m], 8000 if n.startswith("real") else 24000)
    assert counts == 510


def test_mechanisms():
    assert len(D["swap"]) == 6 and len(D["factor"]) == 5
    for r in D["swap"].values():
        assert len(r["own"]) == len(r["swapped"]) == 11
        assert r["planner"] != r["extractor"] and r["charged"] <= 355000
        assert r["calls"] <= 48 and r["wire_hashes"]
    for runs in D["factor"].values():
        assert len(runs) == 3 and all(x["revision"] == D["previous"] for x in runs)
    assert len(D["native"]) == 3
    count = 0
    for case in D["native"].values():
        for t in ("A", "B+"):
            for m in ("hybrid", "pure"):
                count += audit(m, case[t][m], 8000)
    assert count == 36


def test_offline_denominators():
    d = D["offline"]
    assert len(d["impact"]) == 60 and len(d["geometry"]) == 3 and len(D["rank"]) == 5
    for v in d["geometry"].values():
        assert 0 <= v["center"] <= v["overlap"] <= v["embedded_docs"] == 20
        assert v["strata"] == [4, 7] and v["peaks"] == 160
    rates = []
    for g in d["impact"].values():
        assert sum(count for _, _, _, count in g["histogram"]) == g["exposed"]
        for cited, lost, denom, count in g["histogram"]:
            assert g["entries"] == cited + denom and 0 <= lost <= denom
            rates.extend([lost / denom] * count)
    assert len(rates) == d["aggregate"]["exposed"]["n"]
    assert isclose(mean(rates), d["aggregate"]["exposed"]["mean"], abs_tol=1e-6)
    assert d["aggregate"]["sources"] == sum(x["sources"] for x in d["impact"].values())
