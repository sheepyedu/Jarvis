"""Append-only long-document stress. Evaluates writing only. No change to Tier 1."""

import argparse
import asyncio
import random
import time
from contextlib import closing
from pathlib import Path

from adapter import BUDGET, TRACKS
from freeze import CACHE, HERE, Exam, digest, load, save, verify
from judge_wire import require
from protocol import needles
from score import counters
from size import fingerprint

LOCK = HERE / "TIER2_LENGTH_LOCK.json"
SEEDS = (101, 307, 509)


def construct(seed, base):
    rng = random.Random(seed)
    rows = load(CACHE / "inventory.json")
    selection = load(CACHE / "selection.json")
    pr = [x for g in selection["pr"] for x in g]
    skip = set(selection["core"] + pr + selection["visual"])
    long = [r["path"] for r in rows if r["path"] not in skip and r["chars"] >= 350000]
    short = [
        r["path"] for r in rows if r["path"] not in skip and 0 < r["chars"] <= 2500
    ]
    chosen = rng.sample(long, len(selection["core"]))
    result = []
    offsets = {}
    for original, carrier in zip(selection["core"], chosen, strict=True):
        text = base.text(base.numbers[carrier])[:500000]
        at = int(rng.uniform(0.415, 0.585) * len(text))
        annotated = (
            text[:at] + "\n" + base.text(base.numbers[original]) + "\n" + text[at:]
        )
        result.append((carrier, annotated))
        offsets[original] = (carrier, at + 1)
    for file in pr + rng.sample(short, 96):
        result.append((file, base.text(base.numbers[file])))
    rng.shuffle(result)
    docs = [(n, Path(k).name, t) for n, (k, t) in enumerate(result, 1)]
    mapping = {k: n for n, (k, t) in enumerate(result, 1)}
    items = load(CACHE / "needles.json")
    for item in items:
        original, a, b, quote = item["evidence"]
        carrier, shift = offsets[original]
        doc = mapping[carrier]
        require(docs[doc - 1][2][a + shift : b + shift] == quote)
        item["evidence"] = [doc, a + shift, b + shift, quote]
    return docs, items


class Probe:
    def __init__(self, items):
        self.needles = items

    @staticmethod
    def gold(span):
        return span[:3]


def prepare():
    tier1 = verify("pool_XL")
    dest = CACHE / "t2" / "length"
    snapshots = {}
    with closing(Exam("pool_XL")) as base:
        for seed in SEEDS:
            docs, items = construct(seed, base)
            path = dest / f"{seed}.json"
            save(path, {"docs": docs, "items": items})
            snapshots[str(seed)] = digest(path)
    save(
        LOCK,
        {
            "parent": tier1,
            "builder": digest(Path(__file__)),
            "seeds": snapshots,
            "documents": len(docs),
            "long": 30,
            "short_decoys": 96,
            "high_frequency": 48,
            "position": [0.415, 0.585],
            "mode": "write_only",
        },
    )


async def run(track, seed):
    from dreamlite import select

    sig = load(LOCK)
    require(sig["parent"] == verify() and sig["builder"] == digest(Path(__file__)))
    path = CACHE / "t2/length" / f"{seed}.json"
    require(digest(path) == sig["seeds"][str(seed)])
    data = load(path)
    rev = fingerprint()
    dest = path.parent / rev / track / str(seed)
    dest.mkdir(parents=True)
    db = dest / "project.sqlite"
    adapter = select(track)
    t0 = time.monotonic()
    try:
        async with asyncio.timeout(BUDGET["seconds"]):
            w = await adapter.write(db, iter(data["docs"]), BUDGET.copy())
    except (TimeoutError, ValueError, PermissionError):
        w = {"status": "incomplete", "events": adapter.events}
    memory = adapter.published(db)
    result = {
        "status": w["status"],
        "seconds": time.monotonic() - t0,
        "seed": seed,
        "runtime": rev,
        "lock": digest(LOCK),
        "usage": counters(w["events"]),
        "entries": len(memory),
        "needles": needles(Probe(data["items"]), memory),
    }
    require(fingerprint() == rev)
    save(dest / "result.json", result)
    print(track, seed, result["status"], sum(result["needles"]), flush=True)


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("action", choices=("seal", *TRACKS))
    args = p.parse_args()
    if args.action == "seal":
        prepare()
    else:
        for seed in SEEDS:
            asyncio.run(run(args.action, seed))
