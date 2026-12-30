"""Additional experiments only. All contestant logic runs inside the measured package."""

import argparse
import asyncio
import time
from contextlib import closing
from statistics import mean

from freeze import Exam, digest, load, save, verify
from judge_wire import require
from protocol import needles, package, review
from r2 import (
    OLD,
    REAL,
    TRACKS,
    budget,
    detached,
    exam_for,
    historical,
    options,
    paths,
    root,
    validate_write,
)
from score import aggregate, counters
from size import fingerprint
from tier2 import Probe


def inputs(n):
    if n in OLD:
        data = historical(n)
        return Probe(data["items"]), data["docs"]
    with closing(exam_for(n)) as e:
        return e, list(e.documents())


def spans(exam):
    return [exam.gold(x["evidence"]) for x in exam.needles]


def hit(queries, intervals):
    return [
        any(d == n and l <= a and b <= r for n, l, r in intervals)
        for d, a, b in queries
    ]


def reach(exam, w, memory):
    coords = spans(exam)
    initial = w["intervals"][: w["initial_intervals"]]
    cited = [s for m in memory for s in m["spans"]]
    return {
        "first": hit(coords, initial),
        "after": hit(coords, w["intervals"]),
        "cited": hit(coords, cited),
        "published": needles(exam, memory),
    }


def blind(n):
    """Geometric E0. Three equally funded windows per file. No gold in allocation."""
    from dreamlite.writer import allocate

    e, docs = inputs(n)

    def trial(selected):
        lengths = {i: len(t) for i, _, t in docs if i in selected}
        quota = allocate(lengths, budget(n)["reads"])
        windows = []
        for i, length in lengths.items():
            k = quota[i]
            if length == k:
                windows.append([i, 0, k])
            else:
                w = k // 3
                windows.extend(
                    [
                        [i, 0, w],
                        [i, (length - w) // 2, (length - w) // 2 + w],
                        [i, length - k + 2 * w, length],
                    ]
                )
        require(sum(r - l for _, l, r in windows) <= budget(n)["reads"])
        return hit(spans(e), windows)

    return {
        "all": trial({i for i, _, _ in docs}),
        "long": trial({i for i, _, t in docs if len(t) >= 350000}),
    }


async def write_only(t, n, arm, repeat):
    from dreamlite import select

    path = root() / "arm" / arm / t / str(repeat) / n
    if (path / "write.json").exists():
        return
    path.mkdir(parents=True, exist_ok=True)
    db = path / "project.sqlite"
    cfg = budget(n)
    if arm == "headers":
        cfg["contrast"] = False
    elif arm == "unverified":
        cfg["review"] = False
    else:
        raise ValueError
    if n in OLD:
        data = historical(n)
        e = Probe(data["items"])
        docs = iter(data["docs"])
    else:
        e = exam_for(n)
        docs = e.documents()
    adapter = select(t)
    rev = fingerprint()
    start = time.monotonic()
    async with asyncio.timeout(cfg["seconds"]):
        w = await adapter.write(db, docs, cfg)
    w["seconds"] = time.monotonic() - start
    m = adapter.published(db)
    validate_write(w)
    events = w.pop("events")
    require(rev == fingerprint())
    save(path / "memory.json", m)
    save(path / "events.json", events)
    save(
        path / "write.json",
        dict(
            **w,
            runtime=rev,
            config=cfg,
            usage=counters(events),
            memory_sha256=digest(m),
            event_sha256=digest(events),
            needles=needles(e, m),
        ),
    )
    print(t, n, arm, repeat, w["status"], w["charged"], sum(needles(e, m)), flush=True)
    if n not in OLD:
        e.close()


async def reread(t, n, arm, repeat, parallel):
    """Fix the write and read using the other B profile, or hold out verification."""
    from dreamlite import select

    lock = verify()
    if arm == "unverified":
        source = root() / "arm" / arm / t / str(repeat) / n
        reader = t
    elif arm == "switch":
        source = paths(options(t, n, repeat=repeat))[0]
        reader = {"B+": "B-", "B-": "B+"}[t]
    else:
        raise ValueError
    w = load(source / "write.json")
    path = root() / "reread" / arm / t / str(repeat) / n
    memory = load(source / "memory.json")
    require(w["memory_sha256"] == digest(memory))
    key = digest([reader, arm, n, t, repeat, lock, fingerprint(), w["memory_sha256"]])
    if (path / "result.json").exists():
        return
    sem = asyncio.Semaphore(parallel)
    adapter = select(reader)
    with closing(Exam(n)) as e:

        async def one(i, mode, q):
            async with sem:
                f = path / mode / f"{i:02}.json"
                sig = digest([key, mode, q["question"], i])
                if not f.exists():
                    start = time.monotonic()
                    if mode == "pure":
                        row = await detached(options(reader, n), memory, q["question"])
                    else:
                        row = await adapter.hybrid(
                            source / "project.sqlite", q["question"], budget(n)
                        )
                    require(package(e, i, row)["citation_audit"]["grounded"])
                    save(f, dict(row, seconds=time.monotonic() - start, key=sig))
                row = load(f)
                require(row["key"] == sig)
                payload = package(e, i, row)
                await asyncio.gather(
                    *(
                        review(f.parent / ref / f.name, ref, digest(f), payload, lock)
                        for ref in ("DS", "Astra")
                    )
                )

        await asyncio.gather(
            *(one(i, m, q) for m in ("hybrid", "pure") for i, q in enumerate(e.bank))
        )
        stats = {m: aggregate(e, path, m, key, lock) for m in ("hybrid", "pure")}
        save(path / "result.json", dict(stats, key=key))
        print(
            t,
            n,
            arm,
            repeat,
            mean(s["Astra"]["capped"] for s in stats.values()),
            flush=True,
        )


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=["write", "read", "blind"])
    parser.add_argument("track", choices=TRACKS)
    parser.add_argument("name")
    parser.add_argument(
        "--arm", choices=["headers", "unverified", "switch"], default="headers"
    )
    parser.add_argument("--repeat", type=int, default=0)
    parser.add_argument("--parallel", type=int, default=2)
    a = parser.parse_args()
    if a.action == "write":
        asyncio.run(write_only(a.track, a.name, a.arm, a.repeat))
    elif a.action == "blind":
        save(root() / "blind-geometry.json", {n: blind(n) for n in OLD + REAL})
    else:
        asyncio.run(reread(a.track, a.name, a.arm, a.repeat, a.parallel))
