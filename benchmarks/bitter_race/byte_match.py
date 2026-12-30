"""Post-hoc strict-byte diagnostic. Keep both full-score arms intact."""

import asyncio
import copy
import time
from contextlib import closing
from pathlib import Path

from freeze import digest, load, save, verify
from judge_wire import require
from protocol import package, review
from r2 import MAIN, REAL, budget, detached, exam_for, nbytes, options, paths, root
from score import aggregate


def truncate(memory, target):
    """Keep the same order, titles and provenance. Fair-share the remaining text bytes."""
    require(nbytes(memory) >= target)
    result = copy.deepcopy(memory)
    for m in result:
        m["text"] = m["text"][:1]
    while result and nbytes(result) > target:
        result.pop()
    require(result)
    active = list(range(len(result)))
    while active and nbytes(result) < target:
        next_active = []
        share = max(4, (target - nbytes(result)) // len(active))
        for i in active:
            current = nbytes(result)
            original = memory[i]["text"]
            a = len(result[i]["text"])
            b = min(len(original), a + share)
            while a < b:
                mid = (a + b + 1) // 2
                result[i]["text"] = original[:mid]
                if nbytes(result) <= min(current + share, target):
                    a = mid
                else:
                    b = mid - 1
            result[i]["text"] = original[:a]
            if a < len(original):
                next_active.append(i)
        if active == next_active and share <= 4:
            break
        active = next_active
    # Backfill any remaining UTF-8 bytes, never pad a document or invent content.
    for i, m in enumerate(result):
        a = len(m["text"])
        text = memory[i]["text"]
        b = min(len(text), a + target - nbytes(result))
        while a < b:
            mid = (a + b + 1) // 2
            m["text"] = text[:mid]
            if nbytes(result) <= target:
                a = mid
            else:
                b = mid - 1
        m["text"] = text[:a]
    require(nbytes(result) <= target)
    return result


def pair(t, n, i):
    a = load(paths(options(t, n))[0] / "pure" / f"{i:02}.json")
    raw = load(paths(options(t, n, "equal"))[0] / "pure" / f"{i:02}.json")
    require(
        nbytes(a["shown"]) == raw["target_bytes"]
        and nbytes(raw["shown"]) == raw["actual_bytes"]
    )
    target = raw["actual_bytes"]
    memory = truncate(a["shown"], target)
    require(0 <= target - nbytes(memory) <= 4)
    return a, memory, target


def folder(t, n):
    return root() / "paired-bytes" / digest(Path(__file__))[:12] / t / n


async def run():
    lock = verify()
    a_read = asyncio.Semaphore(1)
    b_read = asyncio.Semaphore(4)
    judge = asyncio.Semaphore(3)

    async def process(t, n):
        opts = options(t, n)
        dest = folder(t, n)
        out = dest / "result.json"
        if out.exists():
            return
        key = digest([lock, opts.revision, digest(Path(__file__)), n, t])
        with closing(exam_for(n)) as exam:

            async def one(i, q):
                f = dest / "pure" / f"{i:02}.json"
                sig = digest([key, "pure", q["question"], i])
                if not f.exists():
                    async with a_read if t == "A" else b_read:
                        parent, memory, target = pair(t, n, i)
                        if parent["shown"] == memory:
                            row = parent
                            row["reused"] = True
                        else:
                            start = time.monotonic()
                            row = await detached(opts, memory, q["question"])
                            row["seconds"] = time.monotonic() - start
                            row["reused"] = False
                        require(
                            row["shown"] == memory
                            and row["memory_chars"] <= budget(n)["pure"]
                        )
                        require(package(exam, i, row)["citation_audit"]["grounded"])
                        row.update(
                            key=sig, target_bytes=target, actual_bytes=nbytes(memory)
                        )
                        save(f, row)
                        print("answer", t, n, i, flush=True)
                row = load(f)
                require(row["key"] == sig)
                bundle = package(exam, i, row)
                async with judge:
                    await asyncio.gather(
                        *(
                            review(f.parent / r / f.name, r, digest(f), bundle, lock)
                            for r in ("DS", "Astra")
                        )
                    )
                    print("review", t, n, i, flush=True)

            results = await asyncio.gather(
                *(one(i, q) for i, q in enumerate(exam.bank)), return_exceptions=True
            )
            faults = [
                (i, type(x).__name__)
                for i, x in enumerate(results)
                if isinstance(x, BaseException)
            ]
            if faults:
                print("error", t, n, faults, flush=True)
                return
            save(out, {"key": key, "pure": aggregate(exam, dest, "pure", key, lock)})
            print("complete", t, n, flush=True)

    order = ["pool_XL", *REAL, *[n for n in MAIN if n != "pool_XL"]]
    await asyncio.gather(
        *(process(t, n) for n in order for t in ("B+", "A", "B-", "B_hybrid"))
    )


if __name__ == "__main__":
    asyncio.run(run())
