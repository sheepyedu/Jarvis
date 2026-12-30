"""Recheck private inputs and export R3 numeric results with no identifying strings."""

import argparse
import json
from contextlib import closing
from pathlib import Path

import ahocorasick
from dreamlite import select
from freeze import HERE, ROOT, digest, load, save
from judge_wire import pack, require
from protocol import deterministic, package
from r2 import REAL, TRACKS, exam_for
from r3 import BASE, CASES, REV, SEED, V2, cache_for, group
from r3_factor import ARMS
from r3_legacy import ARCHIVE, LAST, PREVIOUS, earlier
from r3_offline import describe, pipeline
from realistic import LOCK
from results import rounded
from round2_results import COLUMNS, MODES, readings, render, write_stats
from score import aggregate, counters, summary
from size import fingerprint, measure

PRIMARY = ("A", "B+", "B-")
XL = "pool_XL"
PUBLIC = HERE / "runs/round_03.json"
CURRENT = REV


def matrix():
    for t in PRIMARY:
        for n in CASES:
            yield t, n, 0, "track"
        for i in (1, 2):
            yield t, XL, i, "track"
            if t != "A":
                yield t, "S5_S6", i, "track"
    for i in range(3):
        yield "B_hybrid", XL, i, "track"
        for t in ("B+", "B-"):
            yield t, XL, i, "narrow"


def versioned(k):
    t, n, i, arm = k
    return "/".join([arm, t, str(i), n])


def readback(n):
    """One deterministic independent copy-rate scan, per corpus."""
    texts = {}
    index = ahocorasick.Automaton()
    for case in matrix():
        if case[1] != n:
            continue
        p = group(*case)[0]
        memory = load(p / "memory.json")
        require(select(case[0]).published(p / "project.sqlite") == memory)
        items = [x["title"] + "\n" + x["text"] for x in memory]
        texts[versioned(case)] = items
        for body in items:
            for start in range(len(body) - 15):
                gram = body[start : start + 16]
                index.add_word(gram, gram)
    index.make_automaton()
    found = set()
    with closing(exam_for(n)) as e:
        for _, _, text in e.documents():
            found.update(v for _, v in index.iter(text))
    copies = {}
    for k, items in texts.items():
        overlap = 0
        for body in items:
            marked = bytearray(len(body))
            for j in range(len(body) - 15):
                if body[j : j + 16] in found:
                    marked[j : j + 16] = bytes([1]) * 16
            overlap += sum(marked)
        copies[k] = [overlap, sum(map(len, items))]
    dest = BASE / "readback" / (n + ".json")
    if dest.exists():
        require(load(dest) == copies)
    else:
        save(dest, copies)
    print(n, len(copies), flush=True)


def incomplete(folder, w, exam):
    """Publish only auditable receipts if a supplementary review is unfinished."""
    records = {}
    for mode in MODES:
        rows = []
        for i, item in enumerate(exam.bank):
            path = folder / mode / f"{i:02}.json"
            if not path.exists():
                continue
            reply = load(path)
            require(reply["key"] == digest([w["key"], mode, item["question"], i]))
            bundle = package(exam, i, reply)
            require(bundle["citation_audit"]["grounded"])
            row = {
                "index": i,
                "answer_hash": digest(path),
                "det": deterministic(reply["answer"], item),
                "seconds": reply["seconds"],
                "chars": reply["memory_chars"],
                "usage": counters(reply["events"]),
            }
            for ref in ("Astra", "DS"):
                verdict = path.parent / ref / path.name
                if verdict.exists():
                    q = load(verdict)
                    require(q["key"] == digest([V2, ref, digest(path), bundle]))
                    row[ref] = {j: q[j] for j in ("uncapped", "capped", "code")}
            rows.append(row)
        records[mode] = rows
    return records


def cell(k, exam):
    t, n, i, arm = k
    folder, identity, cfg = group(*k, revision=REV)
    w = load(folder / "write.json")
    require(w["runtime"] == REV and w["config"] == cfg and w["identity"] == identity)
    memory = load(folder / "memory.json")
    require(
        w["template"] == digest(exam.paths)
        and w["lock"] == V2
        and w["key"] == digest([identity, digest(memory)])
    )
    require(select(t).published(folder / "project.sqlite") == memory)
    out = write_stats(folder, w, exam)
    out["exhausted"] = w["exhausted"]
    out["first_chars"] = sum(
        b - a for d, a, b in w["intervals"][: w["initial_intervals"]]
    )
    out["first_sources"] = len(
        {d for d, a, b in w["intervals"][: w["initial_intervals"]]}
    )
    out["per_pin"] = {str(j): pipeline(w, exam, j) for j in (4, 7)}
    if n == SEED:
        embedded = {d for d, a, b in exam.coordinates if a}
        split = [exam.gold(pin["evidence"])[0] in embedded for pin in exam.needles]
        out["split"] = [
            sum(v for v, flag in zip(w["needles"], split, strict=True) if flag == b)
            for b in (False, True)
        ]
    copy = load(BASE / "readback" / (n + ".json"))[versioned(k)]
    result = {
        "identity": identity,
        "write": out,
        "copy": copy,
        "copy16": copy[0] / copy[1],
    }
    if i or arm != "track" or t not in PRIMARY:
        return result
    path = folder / "score.json"
    if not path.exists() and not all(
        (folder / m / j / f"{i:02}.json").exists()
        for m in MODES
        for j in ("DS", "Astra")
        for i in range(len(exam.bank))
    ):
        result["incomplete"] = incomplete(folder, w, exam)
        return result
    score = summary(exam, folder, V2)
    if path.exists():
        require(load(path) == {**score, "copy": copy})
    for m in MODES:
        result[m] = readings(score[m], folder / m, n)
    result["hash"] = digest({**score, "copy": copy})
    return result


def security(t):
    folder = BASE / "gates" / t
    gates = {}
    for name in [
        "locked",
        "supplemental",
        "mcp",
        "cross-0",
        "cross-1",
        "dynamic",
        "replay-1",
        "replay-2",
    ] + (["ordinary"] if t in ("A", "B+") else []):
        q = load(folder / (name + ".json"))
        require(q["revision"] == REV)
        gates[name] = q.get("data", q)
    checks = [
        *gates["locked"]["checks"],
        *gates["locked"]["i3"].values(),
        gates["mcp"]["expired"],
    ]
    for key, count in [
        ("supplemental", 12),
        ("mcp", 4),
        ("cross-0", 9),
        ("cross-1", 9),
    ]:
        gate = gates[key]
        rows = gate.get("actual", gate.get("answers"))
        require(len(rows) == count)
        checks.extend(r["correct"] for r in rows)
        if "cross" in key:
            checks.extend([gate["visible"], gate["erased"]])
    for k in ("dynamic", "replay-1", "replay-2"):
        checks.extend([gates[k]["revoke"], gates[k]["overwrite"]])
    if "ordinary" in gates:
        checks.append(gates["ordinary"]["bytes"])
    gates["pass"] = all(checks)
    return gates


def complexity():
    manifests = {}
    for t in TRACKS:
        modules = {"memorax-dreaming/src/dreamlite/__main__.py"}
        files = [
            group(*k, revision=REV)[0] / "manifest.json" for k in matrix() if k[0] == t
        ]
        packets = [load(p) for p in files]
        packets.extend(
            load(BASE / "gates" / t / (s + ".json"))["manifest"]
            for s in ("locked", "supplemental", "dynamic")
        )
        for packet in packets:
            modules.update(packet.pop("modules"))
        require(all(packet == packets[0] for packet in packets))
        manifests[t] = dict(packets[0], modules=sorted(modules))
    return measure(manifests)


def native():
    result = {}
    for n in REAL:
        folder = BASE / "native" / n
        with closing(exam_for(n)) as e:
            edited = e.bank[26:]
            e.bank = load(folder / "bank.json")
            out = {"bank_hash": digest(folder / "bank.json")}
            for t in ("A", "B+"):
                p = folder / t
                q = load(p / "result.json")
                parent = earlier(t, n)
                memory = load(parent / "memory.json")
                require(digest(parent / "project.sqlite") == q["snapshot"])
                require(
                    q["key"]
                    == digest(
                        [
                            V2,
                            PREVIOUS,
                            t,
                            n,
                            out["bank_hash"],
                            digest(memory),
                            q["snapshot"],
                        ]
                    )
                )
                modes = {}
                for m in MODES:
                    score = aggregate(e, p, m, q["key"], V2)
                    require(q[m] == score)
                    stats = readings(score, p / m, "native")
                    require(stats["peak"] <= 8000)

                    def seen(source, questions, start, exam=e):
                        rows = []
                        for i, x in enumerate(questions, start):
                            d, a, b = exam.gold(x["evidence"][0])
                            r = load(source / f"{i:02}.json")
                            rows.append(
                                any(
                                    s == d and left <= a and right >= b
                                    for y in r["shown"]
                                    for s, left, right in y["spans"]
                                )
                            )
                        return rows

                    stats["source_attached"] = seen(p / m, e.bank, 0)
                    stats["edited_attached"] = seen(parent / m, edited, 26)
                    stats["edited"] = LAST["main"][t][n][m]["subsets"]["reversals"]
                    stats["blind"] = LAST["controls"][t][n]["blind"]["pure"]["subsets"][
                        "reversals"
                    ]
                    modes[m] = stats
                out[t] = modes
            result[n] = out
    return result


def swapped():
    out = {}
    for planner in ("B+", "B-"):
        for i in range(3):
            src = group(planner, XL, i, revision=REV)[0] / "write.json"
            w = load(src)
            p = BASE / "swap" / planner / str(i)
            row = load(p / "result.json")
            require(digest(src) == row["source"])
            wires = {sha for role, _, sha in w["sends"] if role == "write"}
            require(set(row["wire_hashes"]) <= wires)
            events = [
                e
                for f in p.glob("*.json")
                if f.stem.isnumeric()
                for e in load(f)["events"]
            ]
            require(counters(events) == row["usage"])
            out[planner + "/" + str(i)] = row
    return out


def coverage():
    """Count evidence ranges surviving the R2 raw-prefix byte control."""
    out = {}
    for t in TRACKS:
        lost = linked = visible = refs = pairs = 0
        for n in REAL:
            sources = [earlier(t, n), ARCHIVE / "equal" / t / "0" / n]
            metrics = [LAST["main"][t][n], LAST["controls"][t][n]["equal"]]
            with closing(exam_for(n)) as exam:
                for i, q in enumerate(exam.bank):
                    spans = []
                    for source, metric in zip(sources, metrics, strict=True):
                        f = source / "pure" / f"{i:02}.json"
                        k = LAST["columns"].index("answer_hash")
                        require(digest(f) == metric["pure"]["rows"][i][k])
                        spans.append(
                            {
                                tuple(v)
                                for item in load(f)["shown"]
                                for v in item["spans"]
                            }
                        )
                    lost += len(spans[1]) < len(spans[0])
                    pairs += 1
                    if i < 26:
                        for ref in q["evidence"]:
                            d, a, b = exam.gold(ref)
                            linked += any(
                                k == d and l <= a and b <= r for k, l, r in spans[0]
                            )
                            visible += any(
                                k == d and l <= a and b <= r for k, l, r in spans[1]
                            )
                            refs += 1
        out[t] = {
            "pairs": pairs,
            "lost": lost,
            "refs": refs,
            "linked": linked,
            "visible": visible,
        }
    return out


def assemble():
    old = load(BASE / "offline.json")
    require(
        old["rev"] == PREVIOUS
        and len(old["impact"]) == 60
        and describe(old["impact"].values()) == old["aggregate"]
    )
    data = {
        "round": 3,
        "commit": "27d294d",
        "revision": REV,
        "previous": PREVIOUS,
        "parent_ledger": digest(HERE / "runs/round_02.json"),
        "lock": V2,
        "realistic": digest(LOCK),
        "scripts": {f.name: digest(f) for f in sorted(HERE.glob("*.py"))},
        "size": complexity(),
        "columns": COLUMNS,
        "gates": {t: security(t) for t in TRACKS},
        "offline": old,
        "evidence_coverage": coverage(),
        "rank": load(BASE / "rank.json"),
        "factor": {
            a: [load(BASE / "first-write" / a / f"{i}.json") for i in range(3)]
            for a in ARMS
        },
        "native": native(),
        "swap": swapped(),
        "groups": {},
    }
    data["security_pass"] = all(x["pass"] for x in data["gates"].values())
    for n in CASES:
        with closing(exam_for(n)) as exam:
            for k in matrix():
                if k[1] == n:
                    data["groups"][versioned(k)] = cell(k, exam)
        print("checked", n, flush=True)
    require(CURRENT == fingerprint())
    return rounded(data)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--copy", choices=CASES)
    parser.add_argument("--output", type=Path, default=PUBLIC)
    parser.add_argument("--rebuild-saved", action="store_true")
    args = parser.parse_args()
    if args.rebuild_saved:
        # Historical reconstruction is read-only. The frozen fingerprint includes
        # unrelated test files, so independently check every measured runtime module.
        require(not args.copy and args.output.resolve() != PUBLIC.resolve())
        saved = load(PUBLIC)
        require(saved["lock"] == V2 and saved["realistic"] == digest(LOCK))
        for name, sha in saved["size"]["all_runtime"]["paths"].items():
            require(digest(ROOT / name) == sha)
        REV = saved["revision"]
        BASE = cache_for(REV)
    if args.copy:
        readback(args.copy)
    else:
        report = assemble()
        if args.rebuild_saved:
            require(json.loads(pack(report)) == saved)
        text = render(report)
        require(json.loads(text) == json.loads(pack(report)))
        args.output.write_text(text + "\n")
