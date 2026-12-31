"""Consumer of immutable publications. Model-bound packets never contain gold."""

import asyncio
import json
import os
import subprocess
import sys
import tempfile
import time
from contextlib import asynccontextmanager, closing

from dreamlite import select
from dreamlite.engine import ANSWER, CHECK, PULL, RETRY, Reader
from dreamlite.store import pack, require
from exam import HOME, load, save
from jarvis_connectors.dreamhost.ledger import Project
from jarvis_connectors.dreamhost.service import Reader as Host
from jarvis_connectors.dreamhost.service import server
from mcp import ClientSession
from mcp.client.stdio import stdio_client
from publish import params, scope
from rules import BUDGET, folder, grid, name


@asynccontextmanager
async def endpoint(job, w, key):
    root = folder(job)
    if job[2] == "zip":
        async with (
            stdio_client(params(root, key)) as (r, wr),
            ClientSession(r, wr) as m,
        ):
            await m.initialize()

            async def invoke(tool, kw):
                row = await m.call_tool(tool, kw)
                assert not row.isError
                return row.structuredContent or json.loads(row.content[0].text)

            yield invoke
    else:
        with closing(
            await Host.open(Project(root / str(w), key), external=True)
        ) as reader:
            mcp = server(reader)

            async def invoke(tool, kw):
                row = await mcp.call_tool(tool, kw)
                return json.loads(row[0].text)

            yield invoke


async def memory(job, w, key):
    if job[2] == "native":
        return list(select(job[1], scope(job)).published(folder(job) / "store.sqlite"))
    async with endpoint(job, w, key) as invoke:
        return (await invoke("context", {}))["items"]


async def via_mcp(track, question, memory, budget, invoke):
    # The product offers tools, not a CLI for hosted generation. Mirror Track.answer's
    # framing, budget, validation and retries with the released tool endpoint wired in.
    loop = asyncio.get_running_loop()
    chosen = track.prepare(memory, question, budget)
    require(chosen)
    reader = Reader(None, chosen)
    events = []
    attempts = []

    def call(tool, kw):
        if tool != "pull":
            return {"error": "Unknown tool"}
        args = {"ids": kw.get("ids", []), "terms": kw.get("terms", [])}
        result = asyncio.run_coroutine_threadsafe(invoke("pull", args), loop).result(
            180
        )
        reader.shown.extend(result["items"])
        attempts.append([len(args["ids"]), len(args["terms"]), len(result["items"])])
        return result

    async def run():
        client = track.backend.fork(events)
        for attempt in range(3):
            limit = budget["online"] if not attempt else 0
            prompt = (
                ANSWER + (CHECK if not attempt else "") + (RETRY if attempt else "")
            )
            ans = await client.complete(
                "read",
                prompt,
                {"items": reader.shown.copy(), "question": question},
                [PULL] if limit else [],
                call,
                limit,
            )
            if reader.valid(ans):
                return dict(
                    answer=ans,
                    shown=reader.shown,
                    events=events,
                    memory_chars=len(pack(chosen)),
                    pulls=attempts,
                )
            events.append({"role": "read", "failures": 1})
        raise ValueError("Invalid citations")

    return await asyncio.to_thread(asyncio.run, run())


def pure(track, question, entries, budget):
    # Only the chosen memory export and the question cross the process boundary.
    data = pack(dict(track=track, question=question, memory=entries, budget=budget))
    with tempfile.TemporaryDirectory() as cwd:
        env = {
            k: v
            for k, v in os.environ.items()
            if k
            in (
                "HOME",
                "PATH",
                "LANG",
                "USER",
                "TMPDIR",
                "PYTHONDONTWRITEBYTECODE",
                "HTTPS_PROXY",
                "HTTP_PROXY",
                "ALL_PROXY",
                "NO_PROXY",
                "CODEX_HOME",
                "ARK_API_KEY",
            )
        }
        if track == "A":
            env.pop("ARK_API_KEY", None)
        result = subprocess.run(
            [sys.executable, "-m", "dreamlite"],
            input=data.encode(),
            env=env,
            capture_output=True,
            timeout=1450,
            cwd=cwd,
            check=False,
        )
        if result.returncode:
            raise RuntimeError("Detached reader failed")
        return json.loads(result.stdout)


async def run(job, w, mode, i):
    root = folder(job)
    dest = root / f"w{w}"
    record = load(root / f"wave{w}.json")
    key = record.get("key")
    if mode == "export":
        save(dest / "memory.json", await memory(job, w, key))
        return
    question = load(HOME / job[0] / "bank.json")[i]["question"]
    budget = {**BUDGET, "pure": int(mode[1:]) * 1000}
    start = time.monotonic()
    if mode.startswith("P"):
        entries = load(dest / "memory.json")
        result = pure(job[1], question, entries, budget)
    elif job[2] == "native":
        result = await select(job[1], scope(job)).hybrid(
            root / "store.sqlite", question, budget
        )
    else:
        async with endpoint(job, w, key) as invoke:
            entries = (await invoke("context", {}))["items"]
            require(entries == load(dest / "memory.json"))
            result = await via_mcp(select(job[1]), question, entries, budget, invoke)
    require(result["memory_chars"] <= budget["pure"])
    save(dest / f"{mode}-{i}.json", dict(result, elapsed=time.monotonic() - start))


if __name__ == "__main__":
    _, job_id, w, mode, i = sys.argv
    job = next(j for j in grid() if name(j) == job_id)
    asyncio.run(run(job, int(w), mode, int(i)))
