"""Auditable public ledger builder for R1. Run on the measured revision with private cache."""

import argparse
import json
import sqlite3
import subprocess
from contextlib import closing
from pathlib import Path
from statistics import mean
from types import SimpleNamespace

from adapter import TRACKS
from freeze import CACHE, HERE, Exam, digest, load, verify
from judge_wire import require
from run import group
from score import counters, summary
from size import fingerprint, measure

ORDER = ("S5_S6", "pool_S", "pool_M", "pool_L", "pool_XL")


def get(track, kind, name, repeat=0):
    args = SimpleNamespace(
        round=int(kind != "legacy"),
        track=track,
        kind=kind,
        repeat=repeat,
        lock=verify(),
        revision=fingerprint(),
    )
    return group(args, name)


def rounded(obj):
    if isinstance(obj, dict):
        return {k: rounded(v) for k, v in obj.items()}
    if isinstance(obj, list):
        return list(map(rounded, obj))
    return round(obj, 6) if isinstance(obj, float) else obj


def exposure(folder, gold):
    """Post-run diagnostic only. Empty batches have no surviving dependency rows."""
    path = folder / "project.sqlite"
    seen, references = set(), []
    with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as db:
        for deps, spans in db.execute(
            "SELECT dependencies,spans FROM memory WHERE body IS NOT NULL"
        ):
            seen.update(json.loads(deps))
            references.extend(json.loads(spans))
    return {
        "distinct_dependencies": len(seen),
        "needle_documents_seen": sum(d in seen for d, _, _ in gold),
        "needle_intervals_cited": sum(
            any(n == d and l <= a and b <= r for n, l, r in references)
            for d, a, b in gold
        ),
    }


def result(track, kind, name, repeat=0):
    folder, identity = get(track, kind, name, repeat)
    row = load(folder / "score.json")
    with closing(Exam(name)) as exam:
        verify(name)
        expected = summary(exam, folder, verify())
        gold = [exam.gold(item["evidence"]) for item in exam.needles]
    require({k: v for k, v in row.items() if k != "copy"} == expected)
    w = row["write"]
    require(
        w["identity"] == identity
        and digest(load(folder / "events.json")) == w["event_sha256"]
    )
    w["hits"] = sum(w["needles"])
    if kind == "track":
        w["exposure"] = exposure(folder, gold)
    w["copy16"] = row["copy"][0] / row["copy"][1] if row["copy"][1] else None
    for mode in w["modes"]:
        details = row[mode]["rows"]
        if kind != "legacy":
            require(row[mode]["traceable"] == row[mode]["n"])
            if mode == "pure":
                require(row[mode]["usage"]["tools"] == 0)
                row[mode]["peak_chars"] = max(x["memory_chars"] for x in details)
        row[mode]["detail_sha256"] = digest(details)
        if kind in ("oracle", "smallest") or repeat:
            del row[mode]["rows"]
    return row


def review_life(track):
    folder, identity = get(track, "track", "life")
    data = load(folder / "result.json")
    require(data["identity"] == identity)
    data["usage"] = counters(data.pop("events"))
    manifest = data.pop("manifest")
    modules = set(manifest["modules"])
    for n in ORDER:
        path, _ = get(track, "track", n)
        observed = load(path / "manifest.json")
        for k in ("prompts", "schemas", "external"):
            require(observed[k] == manifest[k])
        modules.update(observed["modules"])
    # The isolated Pure entry point runs in a separate interpreter.
    modules.add("memorax-dreaming/src/dreamlite/__main__.py")
    return data, dict(manifest, modules=sorted(modules))


def legacy_writes():
    out = []
    for i in range(1, 4):
        cell = CACHE / "noise-v1-d1fb5e2" / str(i)
        w = load(cell / "write.json")
        out.append(
            {
                "hits": sum(w["needles"]),
                "seconds": w["seconds"],
                "tokens": w["tokens"],
                "output": w["tokens"] - w["input"],
                "uncached": w["input"] - w["cached"],
                "cached": w["cached"],
                "events_sha256": digest(cell / "events.jsonl"),
            }
        )
    return out


def assemble():
    from tier2 import LOCK as T2
    from tier2 import SEEDS

    life = {}
    manifests = {}
    for track in TRACKS:
        life[track], manifests[track] = review_life(track)
    data = {
        "round": 1,
        "commit": "e9ef198",
        "fingerprint": fingerprint(),
        "lock": verify(),
        "cli": subprocess.check_output(["codex", "--version"], text=True).strip(),
        "size": measure(manifests),
        "life": life,
        "eligible": all(
            all(x["checks"]) and all(x["i3"].values()) for x in life.values()
        ),
        "track": {},
        "legacy": {},
        "oracle": {},
        "smallest": {},
        "noise": {"legacy_writes": legacy_writes()},
        "tier2": {"lock": digest(T2)},
    }
    for kind in ("legacy", "track", "smallest", "oracle"):
        for t in TRACKS:
            if t == "B+" and kind == "legacy":
                continue
            data[kind][t] = {n: result(t, kind, n) for n in ORDER}
    data["noise"]["legacy_fixed"] = [
        result("B-", "legacy", "S5_S6", i) for i in (1, 2, 3)
    ]
    for name in ("S5_S6", "pool_XL"):
        data["noise"][name] = {
            t: [result(t, "track", name, i) for i in (1, 2)] for t in ("B+", "B-")
        }
    t2 = CACHE / "t2/length"
    require(load(T2)["builder"] == digest(HERE / "tier2.py"))
    for t in TRACKS:
        rows = []
        for seed in SEEDS:
            folder = t2 / fingerprint() / t / str(seed)
            row = load(folder / "result.json")
            path = t2 / f"{seed}.json"
            require(digest(path) == load(T2)["seeds"][str(seed)])
            gold = [item["evidence"][:3] for item in load(path)["items"]]
            row["exposure"] = exposure(folder, gold)
            rows.append(row)
        require(
            all(r["runtime"] == fingerprint() and r["lock"] == digest(T2) for r in rows)
        )
        data["tier2"][t] = rows
    study = get("B+", "track", "S5_S6")[0].parent / (
        "study-" + digest(HERE / "diagnostics.py")[:10]
    )
    data["diagnostics"] = {
        "code": digest(HERE / "diagnostics.py"),
        "planning": load(study / "plans.json"),
        "paired": load(study / "ablation.json"),
    }
    return rounded(data)


def fmt(m):
    if m is None:
        return "—"
    return f"{m['uncapped']:.3f}/{m['capped']:.3f}/{m['fatal']}"


def tokens(u):
    return "/".join(f"{u[k] / 1000:.1f}" for k in ("uncached", "cached", "output"))


def table(data, kind):
    lines = [
        "| 轨道 | 切片 | 写入秒 / 首发秒 | 写入千 Token | 复制率 | 针 | 字面 H/P | DS H · P | Astra H · P | 读千 Token H · P |",
        "|---|---|---:|---:|---:|---:|---|---|---|---|",
    ]
    for t, groupdata in data[kind].items():
        for n, r in groupdata.items():
            w = r["write"]
            stamp = f"{w['seconds']:.1f} / " + (
                f"{w['first_s']:.1f}" if "first_s" in w else "—"
            )
            cp = f"{w['copy16']:.1%}" if w["copy16"] is not None else "—"
            parts = [r.get("hybrid"), r.get("pure")]
            det = " / ".join(f"{m['det']:.3f}" if m else "—" for m in parts)
            scores = [
                " · ".join(fmt(m[j] if m else None) for m in parts)
                for j in ("DS", "Astra")
            ]
            read = " · ".join(tokens(m["usage"]) if m else "—" for m in parts)
            label = n + ({"published": "", "partial": "‡"}.get(w["status"], "†"))
            row = [
                t,
                label,
                stamp,
                tokens(w["usage"]),
                cp,
                f"{w['hits']}/11",
                det,
                *scores,
                read,
            ]
            lines.append("| " + " | ".join(row) + " |")
    return "\n".join(lines)


def native(data):
    rows = ["| 组 | 轨道 | 题数 | DS H · P | Astra H · P |", "|---|---|---|---|---|"]
    for k in ("legacy", "track"):
        for t, g in data[k].items():
            r = g["S5_S6"]
            scores = [
                " · ".join(fmt(r[m]["native15"][j]) for m in ("hybrid", "pure"))
                for j in ("DS", "Astra")
            ]
            rows.append(
                "| "
                + " | ".join(["R0-v2" if k == "legacy" else "R1", t, "15", *scores])
                + " |"
            )
    return "\n".join(rows)


def controls(data):
    rows = [
        "| 原文对照 | 轨道 | 切片 | K | 针 | 复制率 | Pure 字面 | DS | Astra | Pure 千 Token |",
        "|---|---|---|---:|---:|---:|---:|---|---|---|",
    ]
    for kind in ("smallest", "oracle"):
        for t, groupdata in data[kind].items():
            for n, r in groupdata.items():
                w, p = r["write"], r["pure"]
                scores = [fmt(p[j]) for j in ("DS", "Astra")]
                if "native15" in p:
                    for i, j in enumerate(("DS", "Astra")):
                        scores[i] += " · " + fmt(p["native15"][j])
                rows.append(
                    "| "
                    + " | ".join(
                        [
                            kind,
                            t,
                            n,
                            str(w["entries"]),
                            str(w["hits"]) + "/11",
                            f"{w['copy16']:.1%}",
                            f"{p['det']:.3f}",
                            *scores,
                            tokens(p["usage"]),
                        ]
                    )
                    + " |"
                )
    return "\n".join(rows)


def operations(data):
    rows = [
        "| 轨道 | 切片 | 写请求 / 发布批次 | 记忆条数 / 序列化字符 | Pure 峰值 | H 拉取 | 读累计秒 H / P | 读 p95 秒 H / P |",
        "|---|---|---:|---:|---:|---:|---:|---:|",
    ]
    for t, g in data["track"].items():
        for n, r in g.items():
            w, h, p = r["write"], r["hybrid"], r["pure"]
            rows.append(
                f"| {t} | {n} | {w['usage']['rounds']} / {w['waves']} | "
                f"{w['entries']} / {w['serialized']} | {p['peak_chars']} | "
                f"{h['usage']['tools']} | {h['seconds']:.1f} / {p['seconds']:.1f} | "
                f"{h['p95_s']:.1f} / {p['p95_s']:.1f} |"
            )
    return "\n".join(rows)


def noise(data):
    def cell(group, mode, judge):
        ms = [r[mode][judge] for r in group]
        values = [m["capped"] for m in ms]
        return (
            f"{mean(values):.3f}/{max(values) - min(values):.3f}/"
            f"{sum(m['fatal'] for m in ms)}"
        )

    groups = [
        (
            "R0-v2 B- 固定快照",
            "S5_S6",
            [data["legacy"]["B-"]["S5_S6"], *data["noise"]["legacy_fixed"]],
        )
    ]
    for n in ("S5_S6", "pool_XL"):
        for t in ("B+", "B-"):
            groups.append((f"R1 {t}", n, [data["track"][t][n], *data["noise"][n][t]]))
    rows = [
        "| 组 | 切片 | 各次针数 | 答卷数 H / P | DS H · P | Astra H · P |",
        "|---|---|---|---|---|---|",
    ]
    for label, n, replicas in groups:
        hits = " / ".join(str(r["write"]["hits"]) for r in replicas)
        counts = " / ".join(
            str(sum(r[m]["n"] for r in replicas)) for m in ("hybrid", "pure")
        )
        judges = [
            " · ".join(cell(replicas, m, j) for m in ("hybrid", "pure"))
            for j in ("DS", "Astra")
        ]
        rows.append("| " + " | ".join([label, n, hits, counts, *judges]) + " |")
    return "\n".join(rows)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    data = assemble()
    args.output.parent.mkdir(exist_ok=True)
    args.output.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n")
    print(
        table(data, "track"),
        native(data),
        operations(data),
        noise(data),
        table(data, "legacy"),
        controls(data),
        sep="\n\n",
    )
