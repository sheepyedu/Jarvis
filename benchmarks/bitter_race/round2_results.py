"""Rebuild numerical R2 tables. No question, model text, or original offsets exported."""

import argparse
import json
import subprocess
from contextlib import closing
from pathlib import Path
from statistics import mean

import byte_match
import calibrate
import factorial
from ablate import reach
from freeze import HERE, digest, load, verify
from judge_wire import pack, require
from protocol import needles
from r2 import (
    CONTROLS,
    MAIN,
    OLD,
    REAL,
    TRACKS,
    budget,
    exam_for,
    historical,
    options,
    paths,
    root,
    validate_write,
)
from realistic import LOCK
from results import rounded
from score import aggregate, counters, summary
from size import fingerprint, measure
from tier2 import LOCK as HISTORICAL
from tier2 import Probe

JUDGES = ("DS", "Astra")
MODES = ("hybrid", "pure")
USAGE = tuple(counters([]))
COLUMNS = (
    "index",
    "det",
    "seconds",
    "chars",
    "citations",
    "valid",
    "DS_uncapped",
    "DS_capped",
    "DS_flag",
    "Astra_uncapped",
    "Astra_capped",
    "Astra_flag",
    *USAGE,
    "target_bytes",
    "actual_bytes",
    "answer_hash",
    "setup_s",
    "first_token_s",
    "tool_s",
)
WRITE = (
    "seconds",
    "status",
    "waves",
    "nonempty",
    "empty",
    "invalid_ids",
    "verifications",
    "replacements",
    "charged",
    "indexed_s",
    "catalogue_chars",
    "headlines",
    "previews",
    "proposed",
    "shortlisted",
    "selected",
    "first_s",
    "initial_waves",
    "usage",
    "needles",
    "entries",
    "serialized",
    "event_sha256",
    "memory_sha256",
)


def groups(rows):
    require(rows)
    out = {"n": len(rows), "det": mean(x["det"] for x in rows)}
    for j in JUDGES:
        marks = [x[j] for x in rows]
        out[j] = {k: mean(m[k] for m in marks) for k in ("uncapped", "capped")}
        out[j]["fatal"] = sum(m["code"] != "none" for m in marks)
    return out


def readings(mode, source, name):
    details = mode["rows"]
    require(mode["traceable"] == len(details) and not mode["invalid"])
    rows = []
    for i, x in enumerate(details):
        path = source / f"{i:02}.json"
        data = load(path)
        require(digest(path) == x["answer_hash"])
        timings = [
            sum(ev.get(k, 0) for ev in data["events"])
            for k in ("setup_s", "first_token_s", "tool_s")
        ]
        values = [
            i,
            x["det"],
            x["seconds"],
            x["memory_chars"],
            x["trace"]["total"],
            x["trace"]["valid"],
        ]
        for j in JUDGES:
            values.extend(x[j][k] for k in ("uncapped", "capped", "code"))
        values.extend(x["usage"][k] for k in USAGE)
        values.extend(
            [
                data.get("target_bytes"),
                data.get("actual_bytes", len(pack(data["shown"]).encode())),
                x["answer_hash"],
                *timings,
            ]
        )
        require(len(values) == len(COLUMNS))
        rows.append(values)
    output = {k: v for k, v in mode.items() if k != "rows"}
    if name in REAL:
        output["subsets"] = {
            "pool": groups(details[:10]),
            "special": groups(details[10:26]),
            "native15": groups(details[10:18] + details[19:26]),
            "reversals": groups(details[26:]),
        }
    output.update(
        rows=rows,
        detail_sha256=digest(details),
        peak=max(x["memory_chars"] for x in details),
    )
    if source.name == "pure":
        require(output["peak"] <= budget(name)["pure"] and not output["usage"]["tools"])
    return output


def write_stats(folder, w, exam):
    validate_write(w)
    memory = load(folder / "memory.json")
    events = load(folder / "events.json")
    require(
        digest(memory) == w["memory_sha256"] and digest(events) == w["event_sha256"]
    )
    require(counters(events) == w["usage"] and needles(exam, memory) == w["needles"])
    out = {k: w[k] for k in WRITE if k in w}
    out["usage_by_role"] = {
        k: counters([e for e in events if e["role"] == k])
        for k in sorted({e["role"] for e in events})
    }
    out["meter"] = [[role, n] for role, n, _ in w["sends"]]
    out["meter_sha256"] = digest(w["sends"])
    out["funnel"] = reach(exam, w, memory)
    out["count"] = sum(w["needles"])
    out["size"] = len(pack(memory))
    out["memory_bytes"] = len(pack(memory).encode())
    out["write_hash"] = digest(folder / "write.json")
    return out


def result(t, n, k="track", repeat=0):
    folder, identity = paths(options(t, n, k, repeat))
    w = load(folder / "write.json")
    require(w["identity"] == identity)
    if k == "track":
        audit = load(root() / "readback" / (n + ".json"))
        require(audit["revision"] == fingerprint() and audit["verified"])
    if n in OLD:
        e = Probe(historical(n)["items"])
        return write_stats(folder, w, e)
    with closing(exam_for(n)) as exam:
        row = load(folder / "score.json")
        require(
            {a: b for a, b in row.items() if a != "copy"}
            == summary(exam, folder, verify())
        )
        out = {"identity": identity, "hash": digest(folder / "score.json")}
        if k == "track":
            require(row["copy"] == audit["copy"][t + "/" + str(repeat)])
            out["write"] = write_stats(folder, w, exam)
            out["copy"] = row["copy"]
            out["copy16"] = row["copy"][0] / row["copy"][1] if row["copy"][1] else None
        else:
            require(not any(w["usage"].values()))
        for m in w["modes"]:
            out[m] = readings(row[m], folder / m, n)
        return out


def gates():
    manifests = {}
    result = {}
    for t in TRACKS:
        out = {}
        baseline = None
        modules = {"memorax-dreaming/src/dreamlite/__main__.py"}
        packets = []
        stages = ["locked", "supplemental", "dynamic", "mcp", "replay-1", "replay-2"]
        if t in ("A", "B+"):
            stages.append("ordinary")
        for k in stages:
            file = root() / "gates" / t / (k + ".json")
            data = load(file)
            require(data["revision"] == fingerprint())
            if "manifest" in data:
                packets.append(data.pop("manifest"))
            out[k] = data.get("data", data)
        for n in (*MAIN, *REAL, *OLD):
            folder = paths(options(t, n))[0]
            packets.append(load(folder / "manifest.json"))
        for packet in packets:
            modules.update(packet.pop("modules"))
            if not baseline:
                baseline = packet
            require(packet == baseline)
        manifests[t] = dict(baseline, modules=sorted(modules))
        out["pass"] = (
            all(out["locked"]["checks"])
            and all(out["locked"]["i3"].values())
            and out["supplemental"]["accepted"]
            and out["mcp"]["expired"]
            and all(x["correct"] for x in out["mcp"]["actual"])
            and out["dynamic"]["overwrite"]
            and out["dynamic"]["revoke"]
            and all(
                out[x]["revoke"] and out[x]["overwrite"]
                for x in ("replay-1", "replay-2")
            )
            and out.get("ordinary", {"bytes": True})["bytes"]
        )
        result[t] = out
    return result, measure(manifests)


def calibration():
    rows = calibrate.report()
    extra = factorial.report()
    for r in rows:
        if r["id"] in extra:
            r["factor"] = extra[r["id"]]
    require(len([r for r in rows if r["main"]]) == 336)
    return rows


def head_only(t, n):
    path = root() / "arm/headers" / t / "0" / n
    w = load(path / "write.json")
    require(w["runtime"] == fingerprint() and not w["config"]["contrast"])
    if n in OLD:
        return write_stats(path, w, Probe(historical(n)["items"]))
    with closing(exam_for(n)) as exam:
        return write_stats(path, w, exam)


def reread(path):
    n = path.name
    data = load(path / "result.json")
    arm, t, repeat = path.parts[-4:-1]
    source = root() / "arm" / Path(*path.parts[-4:])
    reader = t
    if arm == "switch":
        reader = {"B+": "B-", "B-": "B+"}[t]
        source = paths(options(t, n, repeat=int(repeat)))[0]
    else:
        require(arm == "unverified")
    sha = digest(load(source / "memory.json"))
    require(
        sha == load(source / "write.json")["memory_sha256"]
        and digest([reader, arm, n, t, int(repeat), verify(), fingerprint(), sha])
        == data["key"]
    )
    out = {"reader": reader, "memory_sha256": sha}
    with closing(exam_for(n)) as exam:
        for m in MODES:
            require(aggregate(exam, path, m, data["key"], verify()) == data[m])
            out[m] = readings(data[m], path / m, n)
        if arm == "unverified":
            w = load(source / "write.json")
            require(w["runtime"] == fingerprint() and not w["config"]["review"])
            out["write"] = write_stats(source, w, exam)
    return out


def development():
    rev = "e4afec8c4fd8176b471d5ed6539f3395a471e753e518aa02e73007564d81529e"
    out = {"revision": rev, "commit": "eb47808", "pool_XL": {}}
    with closing(exam_for("pool_XL")) as exam:
        for t in TRACKS[1:]:
            arg = options(t, "pool_XL")
            arg.revision = rev
            folder, identity = paths(arg)
            w = load(folder / "write.json")
            require(w["identity"] == identity)
            out["pool_XL"][t] = write_stats(folder, w, exam)
    return out


def paired_bytes(t, n):
    folder = byte_match.folder(t, n)
    raw = paths(options(t, n, "equal"))[0]
    source = paths(options(t, n))[0]
    data = load(folder / "result.json")
    require(
        data["key"]
        == digest([verify(), fingerprint(), digest(Path(byte_match.__file__)), n, t])
    )
    reused = 0
    with closing(exam_for(n)) as exam:
        require(aggregate(exam, folder, "pure", data["key"], verify()) == data["pure"])
        for i in range(len(exam.bank)):
            item = Path("pure") / f"{i:02}.json"
            row = load(folder / item)
            parent = load(source / item)
            target = load(raw / item)["actual_bytes"]
            require(
                target == row["target_bytes"] and 0 <= target - row["actual_bytes"] <= 4
            )
            require(len(pack(row["shown"]).encode()) == row["actual_bytes"])
            require(row["shown"] == byte_match.truncate(parent["shown"], target))
            reused += int(row["reused"])
    return {"pure": readings(data["pure"], folder / "pure", n), "reused": reused}


def assemble():
    security, size = gates()
    data = {
        "round": 2,
        "commit": "597263a",
        "development": development(),
        "revision": fingerprint(),
        "lock": verify(),
        "realistic": digest(LOCK),
        "historical": digest(HISTORICAL),
        "size": size,
        "columns": COLUMNS,
        "gates": security,
        "security_pass": all(v["pass"] for v in security.values()),
        "cli": subprocess.check_output(["codex", "--version"], text=True).strip(),
        "scripts": {f.name: digest(f) for f in HERE.glob("*.py")},
        "calibration": calibration(),
        "main": {},
        "noise": {},
        "controls": {},
        "matched_bytes": {},
        "historical_results": {},
        "geometry": load(root() / "blind-geometry.json"),
        "headers": {},
        "reread": {},
        "latency": {},
        "auc": {},
    }
    for n in REAL:
        with closing(exam_for(n)) as exam:
            data["auc"][n] = exam.auc
    for t in TRACKS:
        data["main"][t] = {n: result(t, n) for n in (*MAIN, *REAL)}
        data["noise"][t] = {
            n: [result(t, n, repeat=i) for i in (1, 2)] for n in ("S5_S6", "pool_XL")
        }
        data["controls"][t] = {
            n: {k: result(t, n, k) for k in CONTROLS} for n in (*MAIN, *REAL)
        }
        data["matched_bytes"][t] = {n: paired_bytes(t, n) for n in (*MAIN, *REAL)}
        data["historical_results"][t] = {n: result(t, n) for n in OLD}
        print("verified", t, flush=True)
    for t in ("A", "B+", "B-"):
        data["headers"][t] = {n: head_only(t, n) for n in (*OLD, *REAL)}
    for f in sorted((root() / "reread").glob("*/*/*/*/result.json")):
        data["reread"]["/".join(f.parts[-5:-1])] = reread(f.parent)
    for f in sorted((root() / "latency").glob("*/*.json")):
        x = load(f)
        require(x["revision"] == fingerprint())
        replies = x.pop("replies")
        if f.stem == "isolation":
            require(x["isolated"] and x["contexts"] == 3 and not replies)
        else:
            snapshot = data["main"]["A"]["pool_XL"]["write"]["memory_sha256"]
            require(x["snapshot"] == snapshot and len(replies) == len(x["rows"]) == 5)
            for r, a in zip(x["rows"], replies, strict=True):
                require(
                    digest(a["shown"]) == snapshot
                    and r["usage"] == counters(a["events"])
                    and r["valid"] == a["trace"]
                    and not r["usage"]["tools"]
                )
            x["reply_hash"] = digest(replies)
        data["latency"][f.parent.name + "/" + f.stem] = x
    return rounded(data)


def render(value, depth=0):
    """One compact array per numeric answer for usable line-oriented diffs."""
    short = pack(value)
    if len(short) < 180 or not isinstance(value, (list, dict)):
        return short
    if isinstance(value, list) and not any(isinstance(x, (list, dict)) for x in value):
        return short
    indent = "  " * depth
    join = "\n" + indent + "  "
    if isinstance(value, dict):
        entries = [pack(k) + ": " + render(v, depth + 1) for k, v in value.items()]
        begin, end = "{", "}"
    else:
        entries = [render(x, depth + 1) for x in value]
        begin, end = "[", "]"
    return begin + join + ("," + join).join(entries) + "\n" + indent + end


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    data = assemble()
    text = render(data)
    require(json.loads(text) == json.loads(pack(data)))
    args.output.write_text(text + "\n")
