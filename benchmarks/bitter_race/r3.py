"""R3 final run. Writes and adjudication are separately resumable."""

import argparse
import asyncio
import time
from contextlib import closing
from types import SimpleNamespace
from unittest.mock import patch

from freeze import CACHE, digest, load, save, verify
from judge_wire import pack, require
from protocol import needles
from r2 import MAIN, REAL, TRACKS, budget, exam_for, validate_write
from realistic import LOCK
from run import assess, manifest, produce
from score import copy_rates, counters, summary
from size import fingerprint

REV = fingerprint()
V2 = verify()
SEED = REAL[1]
CASES = (*MAIN, SEED)


def cache_for(revision):
    return CACHE / "r3" / f"{revision[:16]}-{V2[:12]}-{digest(LOCK)[:12]}"


BASE = cache_for(REV)


def group(t, n, repeat=0, arm="track", *, revision=REV):
    cfg = budget(n)
    if arm == "narrow":
        require(n == "pool_XL" and t.startswith("B"))
        cfg["shortlist"] = 40
    else:
        require(arm == "track")
    key = digest([3, revision, V2, digest(LOCK), t, n, repeat, arm, cfg])
    return cache_for(revision) / arm / t / str(repeat) / n, key, cfg


async def write(track, exam, folder, identity, cfg):
    from dreamlite import select

    folder.mkdir(parents=True, exist_ok=True)
    path = folder / "project.sqlite"
    adapter = select(track)
    if (folder / "write.json").exists():
        w = load(folder / "write.json")
        require(w["identity"] == identity)
        require(adapter.published(path) == load(folder / "memory.json"))
        return
    require(not path.exists())
    start = time.monotonic()
    async with asyncio.timeout(cfg["seconds"]):
        w = await adapter.write(path, exam.documents(), cfg.copy())
    w["seconds"] = time.monotonic() - start
    validate_write(w)
    mem = adapter.published(path)
    require(mem and len({m["id"] for m in mem}) == len(mem))
    for item in mem:
        require(item["text"] and item["spans"])
        for span in item["spans"]:
            exam.validate(span)
    events = w.pop("events")
    save(folder / "memory.json", mem)
    save(folder / "events.json", events)
    save(folder / "manifest.json", manifest(adapter))
    require(fingerprint() == REV)
    save(
        folder / "write.json",
        dict(
            **w,
            config=cfg,
            runtime=REV,
            needles=needles(exam, mem),
            usage=counters(events),
            entries=len(mem),
            serialized=len(pack(mem)),
            template=digest(exam.paths),
            modes=["hybrid", "pure"],
            memory_sha256=digest(mem),
            event_sha256=digest(events),
            identity=identity,
            lock=V2,
            key=digest([identity, digest(mem)]),
        ),
    )
    print(
        track, exam.name, w["status"], sum(needles(exam, mem)), w["charged"], flush=True
    )


async def gates(track):
    import dynamic_replay
    import gates as checks
    import mcp_live
    import recovery_probe

    await checks.run(track, BASE, REV)
    for module, fn in (
        (mcp_live, mcp_live.probe),
        (dynamic_replay, dynamic_replay.main),
        (recovery_probe, recovery_probe.run),
    ):
        if module is recovery_probe and track not in ("A", "B+"):
            continue
        with patch.object(module, "root", return_value=BASE):
            await fn(track)


async def run(a):
    require(REV == a.revision)
    folder, identity, cfg = group(a.track, a.name, a.repeat, a.arm)
    if a.action == "gates":
        await gates(a.track)
        return
    with closing(exam_for(a.name)) as exam:
        if a.action == "write":
            await write(a.track, exam, folder, identity, cfg)
            return
        w = load(folder / "write.json")
        require(a.arm == "track" and w["identity"] == identity and w["runtime"] == REV)
        opts = SimpleNamespace(
            track=a.track,
            kind=a.arm,
            revision=REV,
            lock=V2,
            parallel=a.parallel,
            repeat=a.repeat,
            round=3,
            name=a.name,
        )
        if a.action == "answer":
            if a.name in MAIN:
                await produce(exam, folder, identity, opts)
            else:
                from r2 import extra

                with patch("r2.paths", return_value=(folder, identity)):
                    await extra(exam, folder, identity, opts)
        elif a.action == "judge":
            await assess(exam, folder, identity, opts)
        else:
            row = summary(exam, folder, V2)
            row["copy"] = copy_rates(exam, load(folder / "memory.json"))
            save(folder / "score.json", row)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "action", choices=["gates", "write", "answer", "judge", "score"]
    )
    parser.add_argument("track", choices=TRACKS)
    parser.add_argument("name", choices=CASES)
    parser.add_argument("--arm", choices=["track", "narrow"], default="track")
    parser.add_argument("--repeat", type=int, default=0)
    parser.add_argument("--revision", default=REV)
    parser.add_argument("--parallel", type=int, default=3)
    asyncio.run(run(parser.parse_args()))
