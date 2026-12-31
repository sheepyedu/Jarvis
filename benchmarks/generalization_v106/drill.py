"""Descriptive stratification only. Never re-grade a response or infer truth from a flag."""

import argparse
from collections import Counter
from pathlib import Path
from statistics import mean

from audit import G2, LEDGER, QUADS, data, select


def full(row, key):
    return bool(row.get(key)) and all(row[key])


def combine(items):
    n = len(items)
    present = [v for v in items if not v.get("missing")]
    both = [v for v in present if all(j in v for j in ("astra", "ds"))]

    def reviews(key):
        scored = [a for a in present if key in a]
        return [
            round(sum(a[key][m] for a in scored) / n, 3) for m in ("raw", "score")
        ] + [sum(a[key]["fatal"] != "none" for a in scored)]

    return [
        n,
        len(present),
        sum(a["strict"] for a in present),
        *reviews("astra"),
        *reviews("ds"),
        sum(a["astra"]["fatal"] != "none" and a["ds"]["fatal"] != "none" for a in both),
        sum(a["usage"]["tools"] > 0 for a in present),
        sum(full(a, "pulled") for a in present),
        sum(full(a, "raw_cited") for a in present),
        sum(full(a, "atoms") for a in present),
    ]


def display(r):
    print(
        "sets track mode planned present det Araw Acap Af Draw Dcap Df both tools pull rawcite atoms"
    )
    for tr in ("A", "B+", "B-", None):
        for mode in (None, "P", "H"):
            xs = [
                v
                for q in select(r, track=tr, arm=None, w=None)
                for k, v in q["answers"].items()
                if mode is None or k.startswith(mode)
            ]
            if xs:
                print("all", tr or "*", mode or "*", *combine(xs))
        for group, ss in [("G2", G2), ("quads", QUADS), ("tier", ["tier"])]:
            for k in ("H24", "P24", "P8", "H8"):
                subset = list(select(r, ss, tr))
                cases = [q["answers"][k] for q in subset if k in q["answers"]]
                if not cases:
                    continue
                print(group, tr or "*", k, *combine(cases))
                if group == "G2":
                    pos = [
                        q["answers"][k]
                        for q in subset
                        if k in q["answers"] and q["kind"] != "absent"
                    ]
                    neg = [
                        q["answers"][k]
                        for q in subset
                        if k in q["answers"] and q["kind"] == "absent"
                    ]
                    print("G2pos", tr or "*", k, *combine(pos))
                    print("G2neg", tr or "*", k, *combine(neg))
    for track in ("A", "B+", "B-"):
        pairs = [
            (q["kind"], k, v)
            for q in select(r, track=track, arm=None, w=None)
            for k, v in q["answers"].items()
            if "ds" in v and "astra" in v
        ]
        print("flags", track, len(pairs))
        for judge in ("astra", "ds"):
            flags = [(c, k, v) for c, k, v in pairs if v[judge]["fatal"] != "none"]
            print(
                judge,
                Counter((m[0], v[judge]["fatal"]) for c, m, v in flags),
                "negative wording",
                sum(v["negative_phrase"] for _, _, v in flags),
                "negative and no full evidence",
                sum(v["negative_phrase"] and not full(v, "shown") for _, _, v in flags),
            )
    for track in ("A", "B+"):
        subset = [q for q in select(r, G2, track) if q["kind"] != "absent"]
        print(
            "G2 stages",
            track,
            {
                k: sum(full(q["write"], k) for q in subset)
                for k in ["source_touched", "overlap", "covered", "memory", "retained"]
            },
        )
        for case in (*QUADS, "tier"):
            tasks = list(select(r, [case], track))
            for kind in (
                ("memo", "table")
                if case in QUADS
                else ("standalone", "buried", "native")
            ):
                sub = [q for q in tasks if q["kind"] == kind]
                if not sub:
                    continue
                print(
                    case,
                    track,
                    kind,
                    "N",
                    len(sub),
                    "nom/admit/ini/final/M",
                    *[
                        sum(full(q["write"], k) for q in sub)
                        for k in (
                            "nominated",
                            "admitted",
                            "initial",
                            "covered",
                            "memory",
                        )
                    ],
                    "linked top24",
                    sum(
                        any(
                            rank and rank <= 24 for rank in q["write"].get("linked", [])
                        )
                        for q in sub
                    ),
                )
                for k in sorted(sub[0]["answers"]):
                    answers = [q["answers"][k] for q in sub]
                    print(k, *combine(answers))
    for group in [G2, QUADS, ["tier"]]:
        for track in ("A", "B+"):
            pairs = [
                q["answers"]
                for q in select(r, group, track)
                if q["kind"] != "absent" and q["answers"]
            ]
            matched = [
                (a.get("H24") or a["H8"], a.get("P24") or a["P8"]) for a in pairs
            ]
            print(
                "paired",
                group[0],
                track,
                "P/H det",
                Counter((p.get("strict", 0), h.get("strict", 0)) for h, p in matched),
            )
            for rev in ("astra", "ds"):
                values = [
                    h[rev]["score"] - p[rev]["score"]
                    for h, p in matched
                    if rev in h and rev in p
                ]
                if values:
                    print(rev, len(values), round(mean(values), 3))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("ledger", type=Path, default=LEDGER, nargs="?")
    display(data(parser.parse_args().ledger))
