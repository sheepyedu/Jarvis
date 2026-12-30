"""Cold process measurements for the signed CLI. No credentials, model or raw output."""

import asyncio
import json
import os
import sqlite3
import statistics
import sys
import tempfile
import time
from contextlib import closing
from pathlib import Path

from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client


async def benchmark(binary, pool, root):
    args = ["--connector", "dreaming", "--root", str(root)]

    async def command(*tail):
        proc = await asyncio.create_subprocess_exec(
            binary, *args, *tail, stdout=asyncio.subprocess.PIPE
        )
        data, _ = await proc.communicate()
        assert proc.returncode == 0
        return json.loads(data)

    async def measure(f, n):
        times = []
        for _ in range(n):
            t = time.perf_counter()
            await f()
            times.append(round(1000 * (time.perf_counter() - t), 3))
        return statistics.median(times)

    p = (await command("create", "benchmark"))["id"]
    paths = [
        next(pool.rglob("clip_" + name + ".md"))
        for name in ("13f06208", "83e392e9", "0ddad8c6", "42980653")
    ]
    ids = (await command("import", p, *paths))["ids"]

    async def show():
        s = await command("show", p)
        assert sum(row["chars"] for row in s["sources"]) == 1123065
        return s

    async def preview():
        r = await command("preview", p, ids[0], "0", "0")
        assert len(r["text"]) == 6000

    result = {
        "show_first": await measure(show, 1),
        "show_warm": await measure(show, 5),
        "preview": await measure(preview, 5),
    }
    s = await show()
    await command(
        "share",
        p,
        "raw",
        "--expected",
        str(s["generation"]),
        str(s["head"]),
        str(s["share_epoch"]),
    )

    async def search():
        params = StdioServerParameters(command=binary, args=args + ["serve-mcp", p])
        async with (
            stdio_client(params) as (read, write),
            ClientSession(read, write) as client,
        ):
            await client.initialize()
            packet = await client.call_tool(
                "search_raw", {"query": "中国电信发行市盈率及网上发行中签率"}
            )
            assert not packet.isError
            hit = (packet.structuredContent or json.loads(packet.content[0].text))[
                "items"
            ][0]
            data = await client.call_tool(
                "read_evidence", {"handle": hit["evidence"][0]}
            )
            assert not data.isError
            text = (data.structuredContent or json.loads(data.content[0].text))["text"]
            assert "16.37" in text and "0.95629301%" in text

    result["mcp_first"] = await measure(search, 1)
    result["mcp_warm"] = await measure(search, 5)
    with closing(sqlite3.connect(root / (p + ".sqlite3"))) as db:
        result["index_bytes"] = db.execute(
            "SELECT length(data) FROM projection WHERE slot='shared'"
        ).fetchone()[0]
    return result


if __name__ == "__main__":
    os.environ.pop("ARK_API_KEY", None)
    with tempfile.TemporaryDirectory() as d:
        print(
            json.dumps(
                asyncio.run(benchmark(sys.argv[1], Path(sys.argv[2]), Path(d))),
                indent=2,
            )
        )
