"""Make an actual paid study and close external sharing mid-run in the signed app."""

import asyncio
import json
import os
import sys
import tempfile
from pathlib import Path

from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client
from study import diff, inventory

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from run import prepare


async def check(binary, pool, root):
    args = ["--connector", "dreaming", "--root", str(root)]

    async def launch(*tail):
        return await asyncio.create_subprocess_exec(
            binary, *args, *tail, stdout=asyncio.subprocess.PIPE, limit=2**23
        )

    async def command(*tail):
        proc = await launch(*tail)
        data, _ = await proc.communicate()
        assert proc.returncode == 0, tail[0]
        return json.loads(data)

    tools = (await command("selftest"))["tools"]
    ready = await command("ready")
    p = (await command("create", "probe"))["id"]
    paths, _ = prepare(pool, root)
    paths = paths[-2:]
    ids = (await command("import", p, *paths))["ids"]
    state = await command("show", p)
    assert state["sharing"] == "private" and ready["ready"]

    async def grant(mode, s):
        return await command(
            "share",
            p,
            mode,
            "--expected",
            str(s["generation"]),
            str(s["head"]),
            str(s["share_epoch"]),
        )

    await grant("raw", state)
    start = await command("show", p)
    segment = start["sources"][0]["segments"][0]["id"]
    server = StdioServerParameters(command=binary, args=args + ["serve-mcp", p])
    async with stdio_client(server) as (read, write), ClientSession(read, write) as mcp:
        await mcp.initialize()
        result = await mcp.call_tool("search_raw", {"query": "收入"})
        assert not result.isError
        packet = result.structuredContent or json.loads(result.content[0].text)
        handle = packet["items"][0]["evidence"][0]
        assert not (await mcp.call_tool("read_evidence", {"handle": handle})).isError
        before = inventory()
        proc = await launch(
            "study",
            p,
            "--progress",
            "--expected",
            str(start["generation"]),
            str(start["head"]),
            "--account",
            ready["pin"],
            "--focus",
            segment,
            "--conflicts",
            "--calls",
            "20",
        )
        closed = False
        events = []
        async for line in proc.stdout:
            row = json.loads(line)
            if "progress" not in row:
                metrics = row
                continue
            events.append(row["progress"])
            if not closed and row["progress"].get("tool"):
                await grant("private", start)
                assert (
                    await mcp.call_tool("read_evidence", {"handle": handle})
                ).isError
                mid = await command("show", p)
                assert mid["head"] == 0 and mid["sharing"] == "private"
                assert (
                    mid["share_epoch"] > start["share_epoch"]
                    and mid["grant_epoch"] == start["grant_epoch"]
                )
                closed = True
        assert await proc.wait() == 0 and closed
        home = diff(before, inventory())
    assert events == metrics["events"] and metrics["targets"] == 1
    end = await command("show", p)
    assert end["head"] == 1 and end["entries"] and end["sharing"] == "private"
    refs = {r["id"] for e in end["entries"] for r in e["evidence"]}
    assert refs
    for ref in refs:
        row = await command("evidence", p, ref, str(end["epoch"]))
        assert any(row["text"] in path.read_text() for path in paths)
    await grant("release", end)
    assert (await command("revoke", p, ids[0], "1"))["head"] == 0
    return {
        "tools": tools,
        "samples": len(ids),
        "closed_during_study": closed,
        "old_reader_denied": True,
        "private_head": end["head"],
        "verified": len(refs),
        "rollback_head": 0,
        "home": home,
        "metrics": metrics,
    }


if __name__ == "__main__":
    os.environ.pop("ARK_API_KEY", None)
    os.umask(0o077)
    with tempfile.TemporaryDirectory() as d:
        result = asyncio.run(check(sys.argv[1], Path(sys.argv[2]), Path(d)))
        print(json.dumps(result, indent=2))
