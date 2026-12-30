"""Audit public R2 arithmetic independently of private inputs or model access."""

import json
from math import isclose
from pathlib import Path
from statistics import mean

D = json.loads((Path(__file__).parent / "runs/round_02.json").read_text())
TRACKS = {"A", "B+", "B-", "B_hybrid"}


def check_scores(group, rows):
    assert len(rows) == group["n"]
    assert isclose(mean(r["det"] for r in rows), group["det"], abs_tol=1e-6)
    for j in ("DS", "Astra"):
        for key in ("capped", "uncapped"):
            assert isclose(
                mean(r[j + "_" + key] for r in rows), group[j][key], abs_tol=1e-6
            )
        assert group[j]["fatal"] == sum(r[j + "_flag"] != "none" for r in rows)


def check_mode(n, mode, stats):
    rows = [dict(zip(D["columns"], r, strict=True)) for r in stats["rows"]]
    assert [r["index"] for r in rows] == list(range(len(rows)))
    assert stats["n"] == (29 if n.startswith("real-") else 16 if n == "S5_S6" else 10)
    for r in rows:
        assert r["citations"] == r["valid"] > 0
        assert r["chars"] <= (8000 if n.startswith("real-") else 24000)
        if mode == "pure":
            assert r["tools"] == 0
        for j in ("DS", "Astra"):
            cap = 1 if r[j + "_flag"] == "none" else 0.25
            assert r[j + "_capped"] == min(cap, r[j + "_uncapped"])
    for k, v in stats["usage"].items():
        assert sum(r[k] for r in rows) == v
    check_scores(stats, rows)
    if n.startswith("real-"):
        parts = stats["subsets"]
        check_scores(parts["pool"], rows[:10])
        check_scores(parts["special"], rows[10:26])
        check_scores(parts["native15"], rows[10:18] + rows[19:26])
        check_scores(parts["reversals"], rows[26:])
    if n == "S5_S6":
        check_scores(stats["native15"], rows[:8] + rows[9:])
    return rows


def check_write(w):
    assert 0 < len(w["meter"]) <= 48
    assert sum(n for role, n in w["meter"]) == w["charged"] <= 355000
    assert w["count"] == sum(w["needles"]) == sum(w["funnel"]["published"])
    assert w["nonempty"] + w["empty"] == w["waves"]
    assert all(
        not a or b
        for a, b in zip(w["funnel"]["first"], w["funnel"]["after"], strict=True)
    )


def test_complete_matrix():
    assert set(D["main"]) == TRACKS
    main = repeat = control = 0
    for t, cases in D["main"].items():
        assert set(cases) == {
            "pool_S",
            "pool_M",
            "pool_L",
            "pool_XL",
            "S5_S6",
            "real-7331",
            "real-9421",
            "real-12043",
        }
        for n, cell in cases.items():
            check_write(cell["write"])
            for m in ("hybrid", "pure"):
                main += len(check_mode(n, m, cell[m]))
            controls = D["controls"][t][n]
            assert set(controls) == {"blind", "upper", "equal"}
            for name, case in controls.items():
                rows = check_mode(n, "pure", case["pure"])
                control += len(rows)
                if name == "equal":
                    assert all(
                        row["actual_bytes"] <= row["target_bytes"] for row in rows
                    )
                    paired = check_mode(n, "pure", D["matched_bytes"][t][n]["pure"])
                    for raw, same in zip(rows, paired, strict=True):
                        assert raw["actual_bytes"] == same["target_bytes"]
                        assert 0 <= raw["actual_bytes"] - same["actual_bytes"] <= 4
        for n in ("S5_S6", "pool_XL"):
            group = D["noise"][t][n]
            assert len({x["identity"] for x in [cases[n], *group]}) == 3
            for cell in group:
                check_write(cell["write"])
                for m in ("hybrid", "pure"):
                    repeat += len(check_mode(n, m, cell[m]))
        for row in D["historical_results"][t].values():
            check_write(row)
    assert (main, repeat, control) == (1144, 416, 1716)


def test_roles_and_evidence():
    assert D["security_pass"]
    for t in TRACKS:
        gate = D["gates"][t]
        assert all(gate["locked"]["i3"].values())
        assert gate["locked"]["checks"] == [True] * 4
        assert len(gate["supplemental"]["actual"]) == 12
        assert len(gate["mcp"]["actual"]) == 4
        for k in ("supplemental", "mcp"):
            assert all(a["correct"] for a in gate[k]["actual"])
        for k in ("dynamic", "replay-1", "replay-2"):
            d = gate[k]
            assert d["revoke"] and d["overwrite"]
            assert all(w["calls"] <= 48 and w["charged"] <= 355000 for w in d["waves"])
    assert all(0.45 < x < 0.55 for x in D["auc"].values())


def test_calibration_and_separation():
    rows = D["calibration"]
    assert sum(x["main"] for x in rows) == 336
    assert len({r["pair"] for r in rows if r["pair"]}) == 59
    assert sum(bool(r["pair"]) for r in rows) == 98
    assert sum("factor" in r for r in rows) == 157
    assert D["development"]["revision"] != D["revision"]
    assert len(D["geometry"]) == 6
    assert set(D["headers"]) == {"A", "B+", "B-"}
    for runs in D["headers"].values():
        assert len(runs) == 6
        for w in runs.values():
            check_write(w)
    assert len(D["reread"]) == 8
    for key, r in D["reread"].items():
        arm, writer, repeat, name = key.split("/")
        if "write" in r:
            assert arm == "unverified" and r["reader"] == writer
            check_write(r["write"])
            w = r["write"]
        else:
            assert arm == "switch" and repeat == "0"
            assert {writer, r["reader"]} == {"B+", "B-"}
            w = D["main"][writer][name]["write"]
        assert w["memory_sha256"] == r["memory_sha256"]
        for mode in ("hybrid", "pure"):
            check_mode(name, mode, r[mode])


def test_isolated_latency():
    study = D["latency"]
    probe = study["exclusive/isolation"]
    assert probe["isolated"] and probe["contexts"] == 3
    for label in (
        "cold-medium",
        "cold-low",
        "warm-low",
        "parallel-low",
        "warm-medium",
        "question-first",
    ):
        group = study["exclusive/" + label]
        assert group["snapshot"] == D["main"]["A"]["pool_XL"]["write"]["memory_sha256"]
        assert group["revision"] == D["revision"] and group["wall"] > 0
        assert [row["i"] for row in group["rows"]] == list(range(5))
        assert not any(row["usage"]["tools"] for row in group["rows"])
