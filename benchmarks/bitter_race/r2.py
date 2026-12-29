"""R2 extensions. Keep the sealed Tier-1 driver, graders and cap unchanged."""

import argparse
import asyncio
import random
import time
from contextlib import closing
from types import SimpleNamespace

from adapter import BUDGET
from freeze import CACHE, SIZES, Exam, digest, load, save, verify
from judge_wire import pack, require
from protocol import needles, package
from realistic import LOCK, SEEDS, Stress
from run import assess, detached, get_track, group, manifest, produce
from score import copy_rates, counters, summary
from size import fingerprint
from tier2 import LOCK as FIRST
from tier2 import Probe

TRACKS = ("A", "B+", "B_hybrid", "B-")
REAL = tuple(f"real-{s}" for s in SEEDS)
OLD = ("old-101", "old-307", "old-509")
MAIN = ("S5_S6", "pool_S", "pool_M", "pool_L", "pool_XL")
CONTROLS = ("blind", "equal", "upper")


def root():
    return (
        CACHE
        / "r2"
        / (fingerprint()[:16] + "-" + verify()[:12] + "-" + digest(LOCK)[:12])
    )


def options(t, name, kind="track", repeat=0, parallel=3):
    return SimpleNamespace(
        track=t,
        kind=kind,
        repeat=repeat,
        parallel=parallel,
        round=2,
        revision=fingerprint(),
        lock=verify(),
        name=name,
    )


def paths(opts):
    if opts.name in SIZES and opts.kind == "track":
        return group(opts, opts.name)
    folder = root() / opts.kind / opts.track / str(opts.repeat) / opts.name
    return folder, digest(
        [
            opts.round,
            opts.kind,
            opts.track,
            opts.repeat,
            opts.name,
            opts.revision,
            opts.lock,
            digest(LOCK),
            digest(FIRST),
            budget(opts.name),
        ]
    )


def budget(name):
    return {**BUDGET, "pure": 8000 if name in REAL else BUDGET["pure"]}


def exam_for(name):
    if name in SIZES:
        verify(name)
        return Exam(name)
    require(name in REAL)
    return Stress(int(name.split("-")[1]))


def historical(name):
    seed = name.split("-")[1]
    path = CACHE / "t2/length" / (seed + ".json")
    sig = load(FIRST)
    require(sig["parent"] == verify() and sig["seeds"][seed] == digest(path))
    return load(path)


def validate_write(stats):
    sends = stats["sends"]
    require(sum(x[1] for x in sends) == stats["charged"] <= BUDGET["reads"])
    require(len(sends) <= BUDGET["calls"])
    require(stats["waves"] == stats["nonempty"] + stats["empty"])


def nbytes(obj):
    return len(pack(obj).encode())


def clips(exam, spans, limit, byte_limit=None):
    """Truncate complete L1 blocks to a fixed allowance with no model-written text."""
    rows = []
    spans = list(dict.fromkeys(tuple(x) for x in spans))
    for i, (n, a, b) in enumerate(spans):
        share = (limit - len(pack(rows))) // (len(spans) - i)
        if share <= 0:
            continue
        lo, hi = 0, min(b - a, share)
        text = exam.text(n)[a : a + hi]

        def make(length, text=text, n=n, a=a):
            return {
                "id": "M" + str(len(rows) + 1),
                "title": "",
                "text": text[:length],
                "spans": [[n, a, a + length]],
            }

        while lo < hi:
            mid = (lo + hi + 1) // 2
            sample = [*rows, make(mid)]
            if len(pack(sample)) <= limit and (
                not byte_limit or nbytes(sample) <= byte_limit
            ):
                lo = mid
            else:
                hi = mid - 1
        if lo:
            rows.append(make(lo))
    return rows


def matched(exam, memory, limit):
    """Same selected evidence, no gold. Round-robin expansion to match UTF-8 bytes."""
    spans = list(dict.fromkeys(tuple(x) for m in memory for x in m["spans"]))
    maximum = nbytes(memory)

    def length(row):
        return len(pack(row)), nbytes(row)

    rows = []
    # Use uniform evidence prefixes, then spend leftover capacity on the same sources.
    for j, (n, a, b) in enumerate(spans):
        width = max(1, min(b - a, maximum // max(1, len(spans)) // 3))
        item = {
            "id": f"M{j + 1}",
            "title": "",
            "text": exam.text(n)[a : a + width],
            "spans": [[n, a, a + width]],
        }
        chars, used = length([*rows, item])
        if chars > limit or used > maximum:
            break
        rows.append(item)
    for item, (n, a, b) in zip(rows, spans, strict=False):
        chars, used = length(rows)
        if min(limit - chars, maximum - used) < 1:
            break
        lo = len(item["text"])
        hi = min(b - a, lo + limit - chars, lo + maximum - used)
        body = exam.text(n)[a : a + hi]
        while lo < hi:
            mid = (lo + hi + 1) // 2
            item["text"] = body[:mid]
            item["spans"][0][-1] = a + mid
            chars, used = length(rows)
            if chars <= limit and used <= maximum:
                lo = mid
            else:
                hi = mid - 1
        item["text"] = body[:lo]
        item["spans"][0][-1] = a + lo
    require(rows and nbytes(rows) <= maximum and len(pack(rows)) <= limit)
    return rows


def control(exam, kind, q, limit, selected):
    if kind == "equal":
        return matched(exam, selected, limit)
    if kind == "blind":
        rng = random.Random(digest([exam.name, "blind"]))
        spans = []
        for n in rng.sample(
            range(1, len(exam.paths) + 1), min(len(exam.paths), max(6, limit // 720))
        ):
            size = len(exam.text(n))
            a = rng.randint(0, max(0, size - 800))
            if size:
                spans.append((n, a, min(size, a + 1100)))
    else:
        require(kind == "upper")
        spans = []
        radius = max(180, (limit // len(q["evidence"]) - 250) // 2)
        for x in q["evidence"]:
            n, a, b = exam.gold(x)
            spans.append((n, max(0, a - radius), min(len(exam.text(n)), b + radius)))
    return clips(exam, spans, limit)


async def extra(exam, folder, identity, opts):
    track = get_track(opts)
    cfg = budget(opts.name)
    main = opts.kind == "track"
    source = paths(options(opts.track, opts.name, repeat=opts.repeat))[0]
    path = source / "project.sqlite"
    folder.mkdir(parents=True, exist_ok=True)
    if not (folder / "write.json").exists():
        if main:
            start = time.monotonic()
            async with asyncio.timeout(cfg["seconds"]):
                w = await track.write(path, exam.documents(), cfg.copy())
            w["seconds"] = time.monotonic() - start
            validate_write(w)
            events = w.pop("events")
            mem = track.published(path)
            require(mem and w["status"] in ("published", "partial"))
            for m in mem:
                for span in m["spans"]:
                    exam.validate(span)
        else:
            mem = []
            w = {"seconds": 0, "status": "control", "charged": 0}
            events = []
        save(folder / "memory.json", mem)
        save(folder / "events.json", events)
        save(
            folder / "write.json",
            dict(
                **w,
                needles=needles(exam, mem),
                usage=counters(events),
                template=digest(exam.paths),
                lock=opts.lock,
                identity=identity,
                key=digest([identity, digest(mem)]),
                event_sha256=digest(events),
                memory_sha256=digest(mem),
                entries=len(mem),
                serialized=len(pack(mem)),
                modes=["hybrid", "pure"] if main else ["pure"],
            ),
        )
    w = load(folder / "write.json")
    require(w["identity"] == identity)
    original = load(source / "memory.json")
    require(digest(original) == load(source / "write.json")["memory_sha256"])
    sem = asyncio.Semaphore(opts.parallel)

    async def one(mode, i, q):
        dest = folder / mode / f"{i:02}.json"
        sig = digest([w["key"], mode, q["question"], i])
        if dest.exists():
            require(load(dest)["key"] == sig)
            return
        async with sem:
            start = time.monotonic()
            chosen = track.prepare(original, q["question"], cfg)
            if mode == "pure":
                supplied = (
                    chosen if main else control(exam, opts.kind, q, cfg["pure"], chosen)
                )
                require(supplied and len(pack(supplied)) <= cfg["pure"])
                if not main:
                    for item in supplied:
                        require(exam.validate(item["spans"][0]) == item["text"])
                result = await detached(opts, supplied, q["question"])
                require(
                    result["shown"] == supplied
                    and result["memory_chars"] <= cfg["pure"]
                )
                result["target_bytes"] = nbytes(chosen)
                result["actual_bytes"] = nbytes(supplied)
            else:
                result = await track.hybrid(path, q["question"], cfg.copy())
                for item in result["shown"]:
                    if item["id"].startswith("M"):
                        require(item in original)
                    else:
                        require(exam.validate(item["spans"][0]) == item["text"])
            result["seconds"] = time.monotonic() - start
            require(package(exam, i, result)["citation_audit"]["grounded"])
            save(dest, dict(result, key=sig))
            print("answer", opts.track, opts.name, mode, i, flush=True)

    await asyncio.gather(
        *(one(m, i, q) for m in w["modes"] for i, q in enumerate(exam.bank))
    )
    require(fingerprint() == opts.revision)
    if not (folder / "manifest.json").exists():
        save(folder / "manifest.json", manifest(track))


async def write_old(opts, folder, identity):
    data = historical(opts.name)
    exam = Probe(data["items"])
    path = folder / "project.sqlite"
    folder.mkdir(parents=True, exist_ok=True)
    track = get_track(opts)
    start = time.monotonic()
    async with asyncio.timeout(BUDGET["seconds"]):
        w = await track.write(path, iter(data["docs"]), BUDGET.copy())
    w["seconds"] = time.monotonic() - start
    validate_write(w)
    mem = track.published(path)
    events = w.pop("events")
    save(folder / "memory.json", mem)
    save(folder / "events.json", events)
    save(
        folder / "write.json",
        dict(
            **w,
            needles=needles(exam, mem),
            usage=counters(events),
            identity=identity,
            event_sha256=digest(events),
            memory_sha256=digest(mem),
            entries=len(mem),
            serialized=len(pack(mem)),
        ),
    )
    save(folder / "manifest.json", manifest(track))


async def main(opts, action):
    folder, identity = paths(opts)
    if action == "gates":
        from gates import run

        await run(opts.track, root(), opts.revision)
    elif opts.name in OLD:
        require(action == "produce")
        await write_old(opts, folder, identity)
    else:
        with closing(exam_for(opts.name)) as exam:
            if action == "produce":
                use_v2 = opts.name in SIZES and opts.kind == "track"
                await (produce if use_v2 else extra)(exam, folder, identity, opts)
            elif action == "judge":
                await assess(exam, folder, identity, opts)
            elif action == "score":
                w = load(folder / "write.json")
                require(
                    w["identity"] == identity
                    and digest(load(folder / "events.json")) == w["event_sha256"]
                )
                result = summary(exam, folder, opts.lock)
                if opts.kind == "track":
                    validate_write(w)
                    result["copy"] = copy_rates(exam, load(folder / "memory.json"))
                save(folder / "score.json", result)
    require(opts.revision == fingerprint())


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=["gates", "produce", "judge", "score"])
    parser.add_argument("track", choices=TRACKS)
    parser.add_argument("name", choices=MAIN + REAL + OLD)
    parser.add_argument("--kind", default="track", choices=("track", *CONTROLS))
    parser.add_argument("--repeat", default=0, type=int)
    parser.add_argument("--parallel", default=3, type=int)
    parser.add_argument("--revision")
    args = parser.parse_args()
    opts = options(args.track, args.name, args.kind, args.repeat, args.parallel)
    if args.revision:
        require(args.revision == opts.revision)
    asyncio.run(main(opts, args.action))
