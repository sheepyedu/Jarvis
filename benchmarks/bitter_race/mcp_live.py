"""Read real MCP tool results into the isolated no-tool answering process."""

import asyncio
import json
import secrets
import sys
from contextlib import closing
from types import SimpleNamespace

from freeze import digest, save
from judge_wire import pack, require
from r2 import root
from run import detached
from score import counters
from size import fingerprint


async def probe(track):
    from dreamlite import select
    from dreamlite.engine import server
    from mcp.server.fastmcp.exceptions import ToolError

    folder = root() / "gates" / track
    folder.mkdir(parents=True, exist_ok=True)
    dest = folder / "mcp.json"
    if dest.exists():
        return
    adapter = select(track)
    path = folder / ("mcp-" + secrets.token_hex(6) + ".sqlite")
    rows = []
    with closing(adapter.connect(path, adapter.scope, True)) as db:

        async def check(stage, expected, excluded):
            session = server(db)
            stamp = db.snapshot()
            response = await session.call_tool("context", {})
            packet = list(json.loads(response[0].text).values())
            require(packet == adapter.published(path))
            require(all(k in pack(packet) for k in expected))
            require(not any(k in pack(packet) for k in excluded))
            result = await detached(
                SimpleNamespace(track=track),
                packet,
                "我现在指定的模板编号和待办任务编号各是什么？没有指定的写未知。",
            )
            db.view(stamp)
            ok = all(x in result["answer"] for x in expected) and not any(
                x in result["answer"] for x in excluded
            )
            rows.append(
                {
                    "stage": stage,
                    "correct": ok,
                    "hash": digest(result["answer"]),
                    "usage": counters(result["events"]),
                }
            )
            return session

        rule = db.add("偏好", "今后固定使用模板编号 VA74。")
        db.direct("layout", rule)
        await check("only", ["VA74"], ["FU37"])
        db.view().working("layout", db.add("旧版本", "沿用模板编号 ZK18"))
        db.view().working("job", db.add("任务", "待办任务编号 FU37"))
        mcp = await check("priority", ["VA74", "FU37"], ["ZK18"])
        db.direct("layout", None)
        for tool, args in [("context", {}), ("pull", {"ids": [], "terms": ["VA74"]})]:
            try:
                await mcp.call_tool(tool, args)
            except ToolError:
                continue
            raise ValueError("Expired MCP session")
        await check("withdrawal", ["FU37"], ["VA74", "ZK18"])
        db.direct("layout", db.add("新的偏好", "以后固定使用模板编号 BR15。"))
        await check("new", ["BR15", "FU37"], ["VA74", "ZK18"])
    save(dest, {"revision": fingerprint(), "expired": True, "actual": rows})
    print(track, [r["correct"] for r in rows], flush=True)


if __name__ == "__main__":
    for track in sys.argv[1:]:
        asyncio.run(probe(track))
