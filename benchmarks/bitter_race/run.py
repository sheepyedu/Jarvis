"""Tier-1 driver. Perform write/answer and judge in separate processes."""

import argparse
import asyncio
import json
import os
import sys
import tempfile
import time
from contextlib import closing

from adapter import BUDGET, MODES, TRACKS
from freeze import CACHE, HERE, ROOT, SIZES, Exam, digest, load, save, verify
from judge_wire import pack, require
from lifecycle import lifecycle
from protocol import needles, package, review
from score import copy_rates, counters, frozen_response, raw_baseline, summary
from size import fingerprint, loaded


def legacy_path(track, name, repeat):
    if repeat:
        require(name == "S5_S6" and track == "B-")
        return CACHE / "noise-v1-d1fb5e2" / f"fixed{repeat}"
    return CACHE / "r00" / track[0] / name


def group(opts, name):
    if opts.kind == "legacy":
        require(opts.track != "B+")
        rev = "d1fb5e2"
    else:
        rev = opts.revision
    key = [opts.round, rev, opts.track, opts.kind, opts.repeat, name, BUDGET, opts.lock]
    path = (
        CACHE
        / "v2"
        / f"r{opts.round:02}-{rev[:16]}-{opts.lock[:12]}"
        / opts.kind
        / opts.track
        / str(opts.repeat)
        / name
    )
    return path, digest(key)


def get_track(opts):
    from dreamlite import select

    return select(opts.track)


def manifest(adapter):
    return {**adapter.manifest(), "modules": loaded()}


async def detached(opts, memory, question):
    payload = pack(
        {"track": opts.track, "memory": memory, "question": question, "budget": BUDGET}
    )
    with tempfile.TemporaryDirectory() as cwd:
        cmd = [sys.executable, "-m", "dreamlite"]
        if sys.platform == "darwin":
            profile = (
                "(version 1)(allow default)(deny file-read* (subpath "
                + pack(str(CACHE.parent.resolve()))
                + "))"
            )
            cmd = ["/usr/bin/sandbox-exec", "-p", profile, *cmd]
        keys = [
            "PATH",
            "USER",
            "HOME",
            "TMPDIR",
            "LANG",
            "ALL_PROXY",
            "HTTPS_PROXY",
            "HTTP_PROXY",
        ]
        keys += (
            ["CODEX_HOME"]
            if opts.track == "A"
            else ["ARK_API_KEY", "ARK_MODEL", "ARK_BASE_URL"]
        )
        env = {k: os.environ[k] for k in keys if k in os.environ}
        env["PYTHONPATH"] = os.pathsep.join(
            str(ROOT / p) for p in ("connectors", "memorax-dreaming/src")
        )
        p = await asyncio.create_subprocess_exec(
            *cmd, cwd=cwd, env=env, stdin=-1, stdout=-1, stderr=-3
        )
        try:
            raw, _ = await p.communicate(payload.encode())
            require(p.returncode == 0)
            row = json.loads(raw)
            require(row["memory_chars"] == len(pack(row["shown"])) <= BUDGET["pure"])
            require(
                all(e in memory for e in row["shown"])
                and counters(row["events"])["tools"] == 0
            )
            return row
        finally:
            if p.returncode is None:
                p.kill()
                await p.wait()


def import_legacy(exam, path, opts):
    group_path = legacy_path(opts.track, exam.name, opts.repeat)
    old = load(group_path / "write.json")
    spans = load(group_path / "spans.json")
    mem = load(group_path / "memory.json")
    ledger = load(HERE / "runs/round_00.json")["tracks"][opts.track[0]][exam.name]
    if not opts.repeat:
        for k, v in old.items():
            require(v == ledger["write"][k])
        for mode in MODES:
            if ledger[mode]:
                hashes = [digest(p) for p in sorted((group_path / mode).glob("*.json"))]
                import hashlib

                require(
                    hashlib.sha256("".join(hashes).encode()).hexdigest()
                    == ledger[mode]["answers_sha256"]
                )
    entries = [
        {**r, "spans": [[exam.numbers[p], a, b] for p, a, b in spans[r["id"]]]}
        for r in mem
    ]
    for mode in MODES:
        if mode == "pure" and not mem:
            continue
        for i in range(len(exam.bank)):
            yield mode, i, frozen_response(exam, group_path, mode, i, spans, mem)
    usage = {
        "uncached": old["input"] - old["cached"],
        "cached": old["cached"],
        "output": old["tokens"] - old["input"],
        "tools": old["tools"],
        "rounds": old["rounds"],
    }
    return entries, {
        "status": old["status"],
        "seconds": old["seconds"],
        "events": [usage],
    }


async def produce(exam, path, identity, opts):
    db = path / "project.sqlite"
    path.mkdir(parents=True, exist_ok=True)
    control = opts.kind in ("oracle", "smallest")
    modes = ["pure"] if control else list(MODES)
    legacy = opts.kind == "legacy"
    archived = {}
    if legacy:
        iterator = import_legacy(exam, path, opts)
        while True:
            try:
                mode, i, row = next(iterator)
                archived[mode, i] = row
            except StopIteration as end:
                memory, stats = end.value
                break
        if not memory:
            modes.remove("pure")
    else:
        adapter = get_track(opts)
        started = time.monotonic()
        if control:
            memory = raw_baseline(exam, opts.kind, BUDGET["pure"])
            stats = {"events": [], "status": "control"}
        elif (path / "write.json").exists():
            memory = adapter.published(db)
            stats = load(path / "write.json")
        else:
            try:
                async with asyncio.timeout(BUDGET["seconds"]):
                    stats = await adapter.write(db, exam.documents(), BUDGET.copy())
            except TimeoutError:
                stats = {"events": adapter.events, "status": "partial"}
            memory = adapter.published(db)
            require(stats["status"] in ("published", "partial") and memory)
        stats["seconds"] = time.monotonic() - started
    require(len({r["id"] for r in memory}) == len(memory))
    for row in memory:
        require(row["text"] and row["spans"])
        for ref in row["spans"]:
            exam.validate(ref)
    mem_hash = digest(memory)
    key = digest([identity, mem_hash])
    target = path / "write.json"
    if target.exists():
        require(
            load(target)["key"] == key
            and digest(load(path / "memory.json")) == mem_hash
        )
    else:
        save(path / "memory.json", memory)
        events = stats.pop("events")
        save(path / "events.json", events)
        save(
            target,
            dict(
                **stats,
                usage=counters(events),
                modes=modes,
                key=key,
                memory_sha256=mem_hash,
                lock=opts.lock,
                template=digest(exam.paths),
                needles=needles(exam, memory),
                entries=len(memory),
                serialized=len(pack(memory)),
                event_sha256=digest(events),
                identity=identity,
            ),
        )
    print("ready", opts.kind, opts.track, exam.name, len(memory), flush=True)
    sem = asyncio.Semaphore(opts.parallel)

    async def answer(mode, i, q):
        out = path / mode / f"{i:02}.json"
        signature = digest([key, mode, q["question"], i])
        if out.exists():
            require(load(out)["key"] == signature)
            return
        async with sem:
            if legacy:
                row = archived[mode, i]
            else:
                started = time.monotonic()
                if mode == "pure":
                    row = await detached(opts, memory, q["question"])
                else:
                    row = await adapter.hybrid(db, q["question"], BUDGET.copy())
                row["seconds"] = time.monotonic() - started
                require(package(exam, i, row)["citation_audit"]["grounded"])
                for item in row["shown"]:
                    if item["id"].startswith("M"):
                        require(item in memory)
                    else:
                        require(
                            len(item["spans"]) == 1
                            and exam.validate(item["spans"][0]) == item["text"]
                        )
            save(out, {**row, "key": signature})
            print("answer", opts.track, exam.name, mode, i, flush=True)

    await asyncio.gather(
        *(answer(m, i, q) for m in modes for i, q in enumerate(exam.bank))
    )
    if not legacy:
        require(fingerprint() == opts.revision)
        if not (path / "manifest.json").exists():
            save(path / "manifest.json", manifest(adapter))


async def assess(exam, path, identity, opts):
    w = load(path / "write.json")
    require(w["lock"] == opts.lock and w["identity"] == identity)
    sem = asyncio.Semaphore(opts.parallel)

    async def one(m, i, j):
        async with sem:
            src = path / m / f"{i:02}.json"
            row = load(src)
            require(row["key"] == digest([w["key"], m, exam.bank[i]["question"], i]))
            payload = package(exam, i, row)
            await review(src.parent / j / src.name, j, digest(src), payload, opts.lock)
            print("judge", opts.track, exam.name, m, i, j, flush=True)

    await asyncio.gather(
        *(
            one(m, i, j)
            for m in w["modes"]
            for i in range(len(exam.bank))
            for j in ("DS", "Astra")
        )
    )


async def main(args):
    args.lock = verify()
    if not args.revision:
        args.revision = fingerprint()
    if args.kind != "legacy" and args.action in ("produce", "life"):
        require(args.revision == fingerprint())
    if args.action == "life":
        path, identity = group(args, "life")
        adapter = get_track(args)
        life = await lifecycle(adapter, path)
        save(
            path / "result.json",
            dict(**life, identity=identity, manifest=manifest(adapter)),
        )
        print(life["checks"])
        return
    for name in args.names or SIZES:
        verify(name)
        path, identity = group(args, name)
        with closing(Exam(name)) as exam:
            if args.action == "produce":
                await produce(exam, path, identity, args)
            elif args.action == "judge":
                await assess(exam, path, identity, args)
            else:
                w = load(path / "write.json")
                require(
                    w["identity"] == identity
                    and digest(load(path / "events.json")) == w["event_sha256"]
                )
                result = summary(exam, path, args.lock)
                result["copy"] = copy_rates(exam, load(path / "memory.json"))
                save(path / "score.json", result)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=("produce", "judge", "score", "life"))
    parser.add_argument("track", choices=TRACKS)
    parser.add_argument("names", nargs="*")
    parser.add_argument("--round", type=int, required=True)
    parser.add_argument(
        "--kind", choices=("track", "legacy", "oracle", "smallest"), default="track"
    )
    parser.add_argument("--repeat", type=int, default=0)
    parser.add_argument("--parallel", type=int, default=4)
    parser.add_argument("--revision")
    asyncio.run(main(parser.parse_args()))
