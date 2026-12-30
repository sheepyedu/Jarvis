"""Python-side cold/warm timing and bounded, synthetic conflict probes."""

import asyncio
import json
import statistics
import sys
import tempfile
import time
from argparse import Namespace
from contextlib import closing
from pathlib import Path

from jarvis_connectors.dreamhost.__main__ import execute, show
from jarvis_connectors.dreamhost.ledger import Project
from jarvis_connectors.dreamhost.service import Reader
from jarvis_connectors.dreamhost.sources import Material


async def speed(root, pool):
    p = Project.create(root, "perf")
    paths = [
        next(pool.rglob("clip_" + name + ".md"))
        for name in ("13f06208", "83e392e9", "0ddad8c6", "42980653")
    ]
    keys = p.ingest(paths)

    async def timeit(operation, count=5):
        times = []
        for _ in range(count):
            t = time.perf_counter()
            await operation()
            times.append((time.perf_counter() - t) * 1000)
        return round(statistics.median(times), 3)

    s = await p.snapshot()
    args = Namespace(
        root=root,
        project=p.id,
        source=keys[0],
        epoch=s.version.epoch,
        action="preview",
        offset=0,
    )
    row = {
        "chars": sum(len(m.text) for m in s.sources.values()),
        "chunks": len(s.chunks),
    }
    row["replay_ms"] = await timeit(p.snapshot)
    row["preview_ms"] = await timeit(lambda: execute(args))
    row["first_show_ms"] = await timeit(lambda: show(p), 1)
    row["warm_show_ms"] = await timeit(lambda: show(p))

    async def search():
        with closing(Reader(p, s)) as r:
            assert (
                await r.call("search_raw", query="中国电信发行市盈率及网上发行中签率")
            )["items"]
            return r.index.reused

    row["first_fts_ms"] = await timeit(search, 1)
    assert await search()
    row["warm_fts_ms"] = await timeit(search)
    row["db_bytes"] = p.path.stat().st_size
    return row


async def probes(root):
    cases = {
        "unmarked": [
            "山麓制造2025年合并销售额为7.52亿元。",
            "山麓制造2025年合并销售额为7.25亿元。",
        ],
        "similar_name": [
            "南城山麓制造2025年合并销售额预测7.25亿元。",
            "山麓制造2025年合并销售额为7.52亿元。",
            "山麓制造2025年合并销售额修订为7.25亿元。",
        ],
        "missing_original": ["山麓制造2025年合并销售额修订为7.25亿元。"],
        "consistent": [
            "山麓制造2025年合并销售额为7.25亿元。",
            "山麓制造2025年合并销售额为7.25亿元。",
        ],
    }
    results = {}
    for k, texts in cases.items():
        p = Project.create(root, k)
        p.add(
            p.version(),
            [
                (str(i), Material(str(i), t, ((0, "s"),), ""))
                for i, t in enumerate(texts)
            ],
        )
        s = await p.snapshot()
        with closing(Reader(p, s)) as r:
            rows = await r.call("search_raw", query="披露中有哪些矛盾", limit=4)
            ids = []
            for item in rows["items"]:
                read = await r.call("read_evidence", handle=item["evidence"][0])
                i = list(s.sources).index(item["id"].split(".")[0])
                assert read["text"] == texts[i]
                ids.append(i)
            results[k] = {
                "priority": [
                    list(s.sources).index(str(c.input_id)) for c in r.index.paired
                ],
                "retrieved": ids,
            }
    return results


async def main():
    with tempfile.TemporaryDirectory() as d:
        root = Path(d)
        print(
            json.dumps(
                {
                    "timings": await speed(root, Path(sys.argv[1])),
                    "controls": await probes(root),
                },
                indent=2,
            )
        )


if __name__ == "__main__":
    asyncio.run(main())
