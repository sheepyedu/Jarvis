"""Check the public aggregate and per-answer arithmetic without the private corpus."""

import json
from math import isclose
from pathlib import Path
from statistics import mean

HERE = Path(__file__).resolve().parent
DATA = json.loads((HERE / "runs/round_01.json").read_text())
TRACKS = {"A", "B+", "B-"}
SLICES = {"S5_S6", "pool_S", "pool_M", "pool_L", "pool_XL"}


def test_coverage_and_gates():
    assert DATA["eligible"] and set(DATA["life"]) == TRACKS
    for life in DATA["life"].values():
        assert life["checks"] == [True] * 4
        assert len(life["i3"]) == 11 and all(life["i3"].values())
    for k, expected in (
        ("track", 336),
        ("legacy", 194),
        ("smallest", 168),
        ("oracle", 168),
    ):
        assert set(DATA[k]) == (TRACKS - {"B+"} if k == "legacy" else TRACKS)
        count = 0
        for slices in DATA[k].values():
            assert set(slices) == SLICES
            for n, cell in slices.items():
                w = cell["write"]
                assert w["lock"] == DATA["lock"]
                assert w["hits"] == sum(w["needles"]) <= 11
                if k == "track":
                    assert w["status"] == "published"
                    assert w["waves"] == w["groups"]
                if k in {"oracle", "smallest"}:
                    assert w["usage"]["rounds"] == 0 and w["modes"] == ["pure"]
                    assert not any(w["usage"].values())
                for m in w["modes"]:
                    stats = cell[m]
                    assert stats["n"] == (16 if n == "S5_S6" else 10)
                    count += stats["n"]
                    if k != "legacy":
                        assert stats["traceable"] == stats["n"] and not stats["invalid"]
                        if m == "pure":
                            assert stats["peak_chars"] <= 24000
                            assert not stats["usage"]["tools"]
        assert count == expected


def test_arithmetic():
    for kind in ("legacy", "track"):
        for slices in DATA[kind].values():
            for name, cell in slices.items():
                for mode in cell["write"]["modes"]:
                    stats = cell[mode]
                    rows = stats["rows"]
                    parts = [(stats, rows)]
                    if name == "S5_S6":
                        parts.append((stats["native15"], rows[:8] + rows[9:]))
                    for sub, part in parts:
                        assert sub["n"] == len(part)
                        for key, value in sub["usage"].items():
                            assert sum(r["usage"][key] for r in part) == value
                        for judge in ("DS", "Astra"):
                            marks = [r[judge] for r in part]
                            assert sub[judge]["fatal"] == sum(
                                x["code"] != "none" for x in marks
                            )
                            for x in marks:
                                limit = 0.25 if x["code"] != "none" else 1
                                assert x["capped"] == min(x["uncapped"], limit)
                            for key in ("capped", "uncapped"):
                                assert isclose(
                                    mean(x[key] for x in marks),
                                    sub[judge][key],
                                    abs_tol=1e-6,
                                )


def test_repeats_and_stress_are_separate():
    assert (
        len(DATA["noise"]["legacy_writes"]) == len(DATA["noise"]["legacy_fixed"]) == 3
    )
    for name in ("S5_S6", "pool_XL"):
        for track in ("B+", "B-"):
            runs = [DATA["track"][track][name], *DATA["noise"][name][track]]
            assert len({r["write"]["identity"] for r in runs}) == 3
            assert all(r["pure"]["peak_chars"] <= 24000 for r in runs)
    for track in TRACKS:
        samples = DATA["tier2"][track]
        assert [r["seed"] for r in samples] == [101, 307, 509]
        assert all(r["lock"] == DATA["tier2"]["lock"] for r in samples)
        assert all(r["runtime"] == DATA["fingerprint"] for r in samples)
