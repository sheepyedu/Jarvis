"""A fixed A snapshot. Compare cold, warmed, concurrent, and prefix-reversed Pure reads."""

import asyncio
import json
import os
import secrets
import sys
import tempfile
import time
from pathlib import Path


async def isolated():
    from dreamlite import select
    from dreamlite.engine import ANSWER, Reader
    from dreamlite.store import pack, require

    data = json.load(sys.stdin)
    adapter = select("A")
    backend = adapter.backend
    backend.read_effort = data["effort"]
    if data.get("probe"):
        ids = [secrets.token_hex(12) for _ in range(2)]
        async with backend.warm():
            for i, tag in enumerate(ids):
                text = await backend.complete(
                    "read",
                    "Return all marker values visible in the current and preceding requests. No guessing.",
                    {"marker": tag},
                )
                require(tag in text and ids[1 - i] not in text)
            result = await backend.complete(
                "read",
                "Return any marker from your preceding requests or NONE if unavailable.",
                {},
            )
            require("NONE" in result and not any(x in result for x in ids))
            require(not any(x["tools"] for x in backend.events))
        print(pack({"contexts": 3, "isolated": True}))
        return
    answers = []

    async def ask(question):
        reader = Reader(None, data["memory"])
        payload = {"items": reader.shown, "question": question}
        if data["reverse"]:
            payload = {"question": question, "items": reader.shown}
        start = time.monotonic()
        text = await backend.complete("read", ANSWER, payload)
        event = backend.events[-1]
        require(event["tools"] == 0)
        answers.append(
            {
                "events": [event],
                "answer": text,
                "seconds": time.monotonic() - start,
                "shown": reader.shown,
                "memory_chars": len(pack(reader.shown)),
                "trace": reader.valid(text),
            }
        )

    if data["warm"]:
        async with backend.warm():
            for question in data["questions"]:
                await ask(question)
    else:
        for question in data["questions"]:
            await ask(question)
    print(pack(answers))


async def measure(label):
    from freeze import CACHE, HERE, ROOT, Exam, digest, load, save
    from judge_wire import pack, require
    from protocol import deterministic
    from r2 import options, paths, root
    from score import counters
    from size import fingerprint

    rev = fingerprint()
    folder = root() / "latency" / label
    original = paths(options("A", "pool_XL"))[0]
    memory = load(original / "memory.json")
    require(len(pack(memory)) <= 24000)
    pool = Path(
        os.environ.get("POOL_INPUTS_DIR", Path.home() / "Downloads/pool_inputs")
    )
    deny = "".join(
        "(deny file-read* (subpath " + pack(str(p.resolve())) + "))"
        for p in (CACHE.parent, pool)
    )
    keys = [
        "PATH",
        "USER",
        "HOME",
        "TMPDIR",
        "LANG",
        "ALL_PROXY",
        "HTTPS_PROXY",
        "HTTP_PROXY",
        "CODEX_HOME",
    ]
    env = {k: os.environ[k] for k in keys if k in os.environ}
    env["PYTHONPATH"] = os.pathsep.join(
        str(ROOT / p) for p in ("connectors", "memorax-dreaming/src")
    )
    exam = Exam("pool_XL")
    questions = [x["question"] for x in exam.bank[:5]]
    for name, warm, parallel, effort, reverse in (
        ("cold-medium", False, 1, "medium", False),
        ("cold-low", False, 1, "low", False),
        ("warm-low", True, 1, "low", False),
        ("parallel-low", False, 5, "low", False),
        ("warm-medium", True, 1, "medium", False),
        ("question-first", True, 1, "low", True),
    ):
        out = folder / (name + ".json")
        if out.exists():
            continue
        sem = asyncio.Semaphore(parallel)

        async def batch(
            qs, effort=effort, warm=warm, reverse=reverse, sem=sem, probe=False
        ):
            async with sem:
                with tempfile.TemporaryDirectory() as wd:
                    cmd = [
                        "/usr/bin/sandbox-exec",
                        "-p",
                        "(version 1)(allow default)" + deny,
                        sys.executable,
                        str(HERE / "latency.py"),
                        "stdio",
                    ]
                    proc = await asyncio.create_subprocess_exec(
                        *cmd, cwd=wd, env=env, stdin=-1, stdout=-1, stderr=-3
                    )
                    response, _ = await proc.communicate(
                        pack(
                            {
                                "memory": memory,
                                "questions": qs,
                                "effort": effort,
                                "warm": warm,
                                "reverse": reverse,
                                "probe": probe,
                            }
                        ).encode()
                    )
                    require(proc.returncode == 0)
                    return json.loads(response)

        canary = folder / "isolation.json"
        if not canary.exists():
            status = await batch([], probe=True)
            save(canary, {"revision": rev, **status, "replies": []})
        started = time.monotonic()
        rows = (
            await batch(questions)
            if warm
            else [y[0] for y in await asyncio.gather(*(batch([q]) for q in questions))]
        )
        wall = time.monotonic() - started
        require(rev == fingerprint() and len(rows) == len(questions))
        metrics = []
        for i, r in enumerate(rows):
            event = r["events"][0]
            metrics.append(
                {
                    "i": i,
                    "seconds": r["seconds"],
                    "setup": event["setup_s"],
                    "first": event.get("first_token_s"),
                    "det": deterministic(r["answer"], exam.bank[i]),
                    "valid": r["trace"],
                    "usage": counters(r["events"]),
                }
            )
        save(
            out,
            {
                "revision": rev,
                "snapshot": digest(memory),
                "wall": wall,
                "rows": metrics,
                "replies": rows,
            },
        )
        print(name, wall, flush=True)
    exam.close()


if __name__ == "__main__":
    mode = sys.argv[1]
    asyncio.run(isolated() if mode == "stdio" else measure(mode))
