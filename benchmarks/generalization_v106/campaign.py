"""Resumable pipeline. Each answer gets two separate, stateless, masked reviews."""

import asyncio
import random
import sys
import time
import traceback
from collections import Counter

from dreamlite.ark import Ark
from dreamlite.store import pack
from exam import HERE, HOME, load, save, sha
from judge_wire import astra
from rules import JUDGE, folder, grid, modes, name, packet, verdict, waves
from seal import verify


def stamp(*args):
    print(time.strftime("%H:%M:%S"), *args, flush=True)


async def reader(job, w, mode, i, dest):
    log = dest.with_suffix(".log")
    with log.open("ab") as fp:
        proc = await asyncio.create_subprocess_exec(
            sys.executable,
            HERE / "read.py",
            name(job),
            str(w),
            mode,
            str(i),
            stdout=fp,
            stderr=fp,
        )
        status = await proc.wait()
    if status or not dest.exists():
        stamp("reader exception", name(job), w, mode, i)
        save(dest.with_suffix(".failed"), {"rc": status})


async def review(profile, body, dest):
    # Retry malformed reviews or failed reviewer transports only. First valid
    # verdict is final; neither reviewer sees a track name or the other's score.
    errors = []
    usage = []
    for n in range(3):
        try:
            async with asyncio.timeout(420):
                if profile == "astra":
                    raw = await astra(JUDGE, pack(body), usage)
                else:
                    raw = await Ark(usage, True).complete("judge", JUDGE, body)
            data = verdict(raw)
            save(dest, dict(data, usage=usage, errors=errors, raw_output=raw))
            return
        except Exception as e:
            errors.append(type(e).__name__)
            with dest.with_suffix(".log").open("a") as f:
                traceback.print_exc(file=f)
            await asyncio.sleep(2**n)
    stamp("judge exception", profile, dest.name, errors)
    save(dest.with_suffix(".failed"), {"errors": errors})


def all_questions():
    for j in grid():
        for w in waves(j):
            for i in range(len(load(HOME / j[0] / "bank.json"))):
                for mode in modes(j, w):
                    yield j, w, mode, i


def paths(job, w, mode, i):
    root = folder(job) / f"w{w}"
    return [root / f"{mode}-{i}{suffix}.json" for suffix in ("", "-astra", "-ds")]


async def main():
    stamp(verify())
    stamp(
        "driver hashes",
        {x: sha(HERE / x) for x in ["publish.py", "read.py", "campaign.py"]},
    )
    readers = {"A": asyncio.Semaphore(4), "B": asyncio.Semaphore(7)}
    judges = {"astra": asyncio.Semaphore(6), "ds": asyncio.Semaphore(10)}
    heavy = asyncio.Semaphore(2)
    available = asyncio.Semaphore(2)
    counts = Counter()

    async def wait_writer(job, w):
        root = folder(job)
        while not (root / f"wave{w}.json").exists():
            if (root / "end.json").exists():
                return False
            await asyncio.sleep(3)
        dest = root / f"w{w}" / "memory.json"
        dest.parent.mkdir(exist_ok=True)
        if not dest.exists():
            async with available:
                await reader(job, w, "export", 0, dest)
        if dest.exists():
            stamp("export", name(job), w, len(load(dest)))
            return True
        return False

    ready = {
        (j, w): asyncio.create_task(wait_writer(j, w))
        for j in grid()
        for w in waves(j)
        if modes(j, w)
    }

    async def one(job, w, mode, i):
        if not await ready[job, w]:
            counts["no_publication"] += 1
            return
        dest, a, b = paths(job, w, mode, i)
        if not (dest.exists() or dest.with_suffix(".failed").exists()):
            lock = (
                mode.startswith("H")
                and job[2] == "host"
                and job[0] not in ("mixed", "long")
            )
            if lock:
                await heavy.acquire()
            try:
                async with readers[job[1][0]]:
                    await reader(job, w, mode, i, dest)
            finally:
                if lock:
                    heavy.release()
        if not dest.exists():
            counts["reader_fail"] += 1
            return
        counts["answered"] += 1
        task = load(HOME / job[0] / "bank.json")[i]
        packet_data = packet(job[0], task, load(dest))

        async def judge(profile, p):
            if not (p.exists() or p.with_suffix(".failed").exists()):
                async with judges[profile]:
                    await review(profile, packet_data, p)
            counts[profile if p.exists() else "judge_fail"] += 1

        await asyncio.gather(judge("astra", a), judge("ds", b))

    items = list(all_questions())
    random.Random(92813).shuffle(items)
    tasks = [asyncio.create_task(one(*args)) for args in items]
    while any(not t.done() for t in tasks):
        await asyncio.wait(tasks, timeout=25)
        stamp("progress", len(items), dict(counts))
        for task in tasks:
            if task.done() and task.exception():
                traceback.print_exception(task.exception())
                raise RuntimeError("pipeline exception")
    await asyncio.gather(*tasks)
    stamp("complete", dict(counts))


if __name__ == "__main__":
    asyncio.run(main())
