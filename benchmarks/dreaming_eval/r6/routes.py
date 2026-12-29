"""Frozen-release stdio MCP evaluations. No model call or raw text in the report."""

import asyncio
import json
import os
import sys
import tempfile
from contextlib import closing
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "r5"))
from corpus import CLIPS, QUESTIONS
from dreaming.agent.bridge import pack
from dreaming.agent.notes import Reference
from dreaming.agent.recall import _handle
from jarvis_connectors.dreamhost.ledger import Project
from jarvis_connectors.dreamhost.service import Reader, server
from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client
from score import coords, covers, positions

CAPS = ((4, 12000), (8, 12000), (12, 16000))


async def serve(root, key, mode):
    p = Project(Path(root), key)
    s = await p.snapshot(external=True)
    with closing(Reader(p, s, raw_only=mode.startswith("raw"))) as r:
        r.index.route = mode.endswith("paired")
        await server(r).run_stdio_async()


def long_questions(s):
    tasks = []
    for i, j in enumerate((1, 3)):
        _key, article = CLIPS[j]
        name, q, targets = QUESTIONS[j]
        text = list(s.sources.values())[i].text
        clip = text.split("\n\n---\n\n")[article]
        assert text.count(clip) == 1
        gold = []
        for _, needle in targets:
            assert clip.count(needle) == 1
            a = text.index(clip) + clip.index(needle)
            gold.append((i, 1, a, a + len(needle)))
        tasks.append((name, q, gold))
        full = (
            "中国电信上市首日收盘价和涨幅"
            if i == 0
            else "控股股东增持金额下限和计划期限"
        )
        tasks.append((name + "_formal", full, gold))
    return tasks


async def trial(call, query, goals, s, handles, direct=False):
    packet = (
        await call("search_raw", query=query, limit=4)
        if direct
        else await call("build_context", query=query, limit=8, budget=8000)
    )
    size = len(pack(packet))
    result = {
        "packet": size,
        "items": len(packet["items"]),
        "degraded": packet.get("degraded", []),
        "steps": [],
    }
    # Joint caps. Stop on packet exhaustion or the maximum number of different
    # receipts, never on the hidden answers. Overruns are charged, not ignored.
    visited = set()
    for item in packet["items"]:
        for h in item.get("evidence", []):
            key = h.split(":")[0]
            if key in visited or len(visited) >= 12 or size >= 16000:
                continue
            visited.add(key)
            chunk = handles[key]
            r = await call("read_evidence", handle=h)
            assert (
                r["text"] == chunk.text
                and r["version"] == str(chunk.revision)
                and r["next_offset"] is None
            )
            size += len(pack(r))
            span = coords(s, [chunk])[0]
            result["steps"].append({"kind": item["kind"], "span": span, "chars": size})
    for n, cap in CAPS:
        rows = []
        for row in result["steps"][:n]:
            # Reserve 1,850 chars for a 1,600-char chunk plus its envelope before
            # asking. An unexpected escape-heavy overrun is still charged below.
            if (rows[-1]["chars"] if rows else result["packet"]) + 1850 > cap:
                break
            rows.append(row)
            if row["chars"] >= cap:
                break
        earned = rows[-1]["chars"] if rows else result["packet"]
        spans = [row["span"] for row in rows if row["chars"] <= cap]
        hits = [i for i, g in enumerate(goals) if covers(spans, g)]
        result[str(n)] = {
            "reads": len(rows),
            "rpc": 1 + len(rows),
            "chars": earned,
            "over": earned > cap,
            "targets": hits,
            "ok": bool(goals and len(hits) == len(goals) and earned <= cap),
        }
    result["first_complete"] = next(
        (
            {"reads": i, "chars": row["chars"]}
            for i, row in enumerate(result["steps"], 1)
            if goals
            and all(covers([v["span"] for v in result["steps"][:i]], g) for g in goals)
        ),
        None,
    )
    return result


async def evaluate(p, s, tasks, mode):
    params = StdioServerParameters(
        command=sys.executable,
        args=[str(Path(__file__).resolve()), "serve", str(p.path.parent), p.id, mode],
        env={"PYTHONPATH": os.environ.get("PYTHONPATH", "")},
    )
    handles = {
        _handle(Reference("chunk", k, str(c.revision))): c for k, c in s.chunks.items()
    }
    async with (
        stdio_client(params) as (reader, writer),
        ClientSession(reader, writer) as m,
    ):
        await m.initialize()

        async def call(tool, **kw):
            row = await m.call_tool(tool, kw)
            assert not row.isError, tool
            return row.structuredContent or json.loads(row.content[0].text)

        grid = {k: await trial(call, q, gold, s, handles) for k, q, gold in tasks}
        if "global" in grid:
            _, q, g = next(task for task in tasks if task[0] == "global")
            direct = await trial(call, q, g, s, handles, True)
        else:
            direct = None
        return {
            "by_cap": {
                n: sum(row[str(n)]["ok"] for row in grid.values()) for n, _ in CAPS
            },
            "queries": grid,
            "overview_raw4": direct,
        }


async def run(folder, n):
    long = (folder / "project").exists() or folder.name == "long"
    keypath = folder / "key" if (folder / "key").exists() else folder / "project"
    if not keypath.exists():
        keypath = folder.parent / "base" / "key"
    origin = Project(folder, keypath.read_text())
    with tempfile.TemporaryDirectory() as work:
        p = Project(Path(work), origin.id)
        p.path.touch(mode=0o600)
        import sqlite3

        with origin.connection() as db, closing(sqlite3.connect(p.path)) as clone:
            db.backup(clone)
        with p.connection(write=True) as db:
            db.execute("DELETE FROM releases WHERE id>?", (n,))
            db.execute("UPDATE project SET head=?", (n,))
            db.execute("DROP TABLE IF EXISTS projection")
        v = p.version()
        p.share("release", (v.generation, v.head, v.share_epoch))
        s = await p.snapshot(external=True)
        if long:
            tasks = long_questions(s)
            modes = ["raw", "combined"]
        else:
            gold = positions(s, QUESTIONS, None)
            tasks = [(k, q, gold[k]) for k, q, _ in QUESTIONS]
            modes = ["raw", "combined", "raw_paired", "combined_paired"]
        return {
            "caps": CAPS,
            "gold": {k: g for k, q, g in tasks},
            "grid": {mode: await evaluate(p, s, tasks, mode) for mode in modes},
        }


if __name__ == "__main__":
    if sys.argv[1] == "serve":
        asyncio.run(serve(*sys.argv[2:]))
    else:
        print(
            json.dumps(
                asyncio.run(run(Path(sys.argv[1]), int(sys.argv[2]))),
                separators=(",", ":"),
            )
        )
