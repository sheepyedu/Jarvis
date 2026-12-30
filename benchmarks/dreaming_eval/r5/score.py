"""Evaluate private fixtures via public MCP calls. Emits counts and coordinates only."""

import asyncio
import json
import os
import sys
import tempfile
from contextlib import closing
from dataclasses import replace
from pathlib import Path

from corpus import CLIPS, QUESTIONS, corpus
from dreaming.agent.bridge import pack
from dreaming.agent.notes import Reference
from dreaming.agent.recall import _handle
from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client

from jarvis_connectors.dreamhost.anchors import numbers
from jarvis_connectors.dreamhost.ledger import Project
from jarvis_connectors.dreamhost.service import Reader, server
from jarvis_connectors.dreamhost.sources import extract


def grant(p, mode):
    v = p.version()
    p.share(mode, (v.generation, v.head, v.epoch))


def coords(s, refs):
    ids = list(s.sources)
    return [(ids.index(str(c.input_id)), c.revision, *c.source_spans[0]) for c in refs]


def covers(spans, goal):
    i, version, pos, end = goal
    for item, rev, a, b in sorted(spans):
        if (item, rev) == (i, version) and a <= pos < b:
            pos = b
    return pos >= end


def landing(s):
    cs = s.chunks
    pool = set().union(*(set(numbers(c.text)) for c in cs.values()))
    rows = []
    for p in s.pages:
        cited = set().union(*(set(numbers(cs[r.key].text)) for r in p.citations))
        nums = numbers(p.body)
        hits = sum(n in cited for n in nums)
        elsewhere = sum(n in pool - cited for n in nums)
        rows.append(
            {
                "page": p.page_id,
                "version": p.version,
                "kind": p.page_type,
                "refs": len(p.citations),
                "count": len(nums),
                "cited": hits,
                "other": elsewhere,
                "missing": len(nums) - hits - elsewhere,
            }
        )
    return {
        "pages": rows,
        "total": {
            k: sum(row[k] for row in rows)
            for k in ("count", "cited", "other", "missing")
        },
    }


def positions(s, questions, clips):
    keys = list(s.sources)
    gold = {}
    for name, _, targets in questions:
        gold[name] = []
        for i, word in targets:
            doc = s.sources[keys[i]].text
            article = clips[i][1].text if clips else doc
            assert doc.count(article) == 1
            a = doc.index(article) + article.index(word)
            gold[name].append((i, s.manifest[keys[i]], a, a + len(word)))
    return gold


async def probe(call, s, q, gold, budget=8000, limit=8, max_pages=3, max_reads=24):
    by_handle = {
        _handle(Reference("chunk", k, str(c.revision))): c for k, c in s.chunks.items()
    }
    reached = {k: set() for k in ("raw", "wiki", "note", "all")}
    cursor = ""
    evidence = {}
    steps = []
    found = None
    size = 0
    rows = 0
    for page in range(1, max_pages + 1):
        packet = await call(
            "build_context",
            **(
                {"cursor": cursor, "budget": budget}
                if cursor
                else {"query": q, "budget": budget, "limit": limit}
            ),
        )
        size += len(pack(packet))
        rows += len(packet["items"])
        for item in packet["items"]:
            for handle in item.get("evidence", []):
                if handle not in evidence:
                    if len(evidence) >= max_reads:
                        continue
                    c = by_handle[handle.split(":")[0]]
                    read = await call("read_evidence", handle=handle)
                    size += len(pack(read))
                    assert (
                        read["next_offset"] is None
                        and read["text"] == c.text
                        and read["version"] == str(c.revision)
                    )
                    evidence[handle] = coords(s, [c])[0]
                for layer in ("all", item["kind"]):
                    reached[layer].add(evidence[handle])
                if gold and not found and all(covers(reached["all"], g) for g in gold):
                    found = {
                        "page": page,
                        "reads": len(evidence),
                        "rpc": page + len(evidence),
                        "chars": size,
                    }
        cursor = packet.get("next_cursor")
        steps.append(
            {
                "page": page,
                "items": rows,
                "reads": len(evidence),
                "chars": size,
                "targets": {
                    k: [i for i, g in enumerate(gold) if covers(spans, g)]
                    for k, spans in reached.items()
                },
                "cursor": bool(cursor),
                "degraded": bool(packet.get("degraded")),
            }
        )
        if not cursor or len(evidence) >= max_reads:
            break
    return {"first_complete": found, "steps": steps}


async def serve(path, key, legacy, raw):
    p = Project(Path(path), key)
    s = await p.snapshot(external=True)
    with closing(Reader(p, s, legacy=legacy == "single", raw_only=raw == "raw")) as r:
        await server(r).run_stdio_async()


async def grid(p, s, gold, legacy, raw):
    args = [
        str(Path(__file__).resolve()),
        "serve",
        str(p.path.parent),
        p.id,
        legacy,
        raw,
    ]
    params = StdioServerParameters(
        command=sys.executable,
        args=args,
        env={"PYTHONPATH": os.environ.get("PYTHONPATH", "")},
    )
    async with (
        stdio_client(params) as (receive, send),
        ClientSession(receive, send) as client,
    ):
        await client.initialize()

        async def call(name, **kwargs):
            r = await client.call_tool(name, kwargs)
            assert not r.isError, name
            return r.structuredContent or json.loads(r.content[0].text)

        tests = {name: await probe(call, s, q, gold[name]) for name, q, _ in QUESTIONS}
        # Exploratory controls, never counted as extra holdout questions.
        extra = {"alias_only": await probe(call, s, "昆仑", gold["alias"])}
        catalogue = await call("list_knowledge", limit=20)
        by_handle = {
            _handle(Reference("chunk", k, str(c.revision))): c
            for k, c in s.chunks.items()
        }
        seen = set()
        pages = reads = 0
        for item in catalogue["items"]:
            if reads >= 24 or all(covers(seen, t) for t in gold["global"]):
                break
            page = await call(
                "read_knowledge",
                layer=item["layer"],
                key=item["id"],
                version=item["version"],
            )
            pages += 1
            for handle in page["evidence"]:
                if reads >= 24:
                    break
                chunk = by_handle[handle]
                span = coords(s, [chunk])[0]
                if span not in seen:
                    read = await call("read_evidence", handle=handle)
                    assert read["text"] == chunk.text and read["version"] == str(
                        chunk.revision
                    )
                    reads += 1
                    seen.add(span)
        extra["catalogue"] = {
            "pages": pages,
            "reads": reads,
            "global_hits": sum(covers(seen, t) for t in gold["global"]),
        }
        return tests, extra


async def medium(root, mode):
    path = root / mode
    p = Project(path, (root / "base" / "key").read_text())
    assert p.version().head == 1
    grant(p, "release")
    s = await p.snapshot(external=True)
    gold = positions(s, QUESTIONS, None)
    report = {
        "gold": gold,
        "documents": len(s.sources),
        "chunks": len(s.chunks),
        "chars": sum(len(c.text) for c in s.chunks.values()),
        "landing": landing(s),
        "notes": len(await s.store.load_notes(s.scope)),
        "metrics": s.metrics,
        "covered": sum(s.covered(k) for k in s.library),
        "grid": {},
    }
    for index in ("single", "mixed"):
        for layer in ("raw", "combined"):
            test, extra = await grid(p, s, gold, index, layer)
            totals = {
                lane: sum(
                    len(test[k]["steps"][0]["targets"][lane]) == len(v)
                    for k, v in gold.items()
                    if v
                )
                for lane in ("all", "raw", "wiki", "note")
            }
            totals["paged"] = sum(bool(t["first_complete"]) for t in test.values())
            report["grid"][index + "_" + layer] = {
                "first": totals,
                "queries": test,
                "exploratory": extra,
            }
    return report


async def million(pool):
    questions = QUESTIONS[:4]
    originals = [
        "中国电信发行市盈率及网上发行中签率",
        "中国电信上市首日收盘价和涨幅",
        "中国电信2021年上半年经营收入和营收口径是否一致",
        "控股股东增持金额下限和计划期限",
    ]
    clips = corpus(pool)
    with tempfile.TemporaryDirectory() as root:
        output = {}
        for layout in (1, 2):
            p = Project.create(Path(root), "million")
            p.add(
                p.version(),
                [
                    (
                        k,
                        replace(
                            extract(next(pool.rglob("clip_" + k + ".md"))),
                            layout=layout,
                        ),
                    )
                    for k, _ in CLIPS
                ],
            )
            grant(p, "raw")
            s = await p.snapshot(external=True)
            gold = positions(s, questions, clips)
            record = {
                "chunks": len(s.chunks),
                "documents": len(s.library),
                "chars": sum(len(c.text) for c in s.chunks.values()),
                "gold": gold,
                "queries": {},
            }
            for legacy in (True, False):
                with closing(Reader(p, s, legacy=legacy, raw_only=True)) as r:
                    for variant, queries in [
                        ("original", originals),
                        ("alternate", [q for _, q, _ in questions]),
                    ]:
                        group = {}
                        for (slug, _, _), q in zip(questions, queries, strict=True):
                            rank = coords(
                                s, await r.index.sparse(q, None, len(s.chunks))
                            )
                            group[slug] = {
                                "ranks": [
                                    next(
                                        (
                                            i
                                            for i, span in enumerate(rank, 1)
                                            if covers([span], g)
                                        ),
                                        None,
                                    )
                                    for g in gold[slug]
                                ],
                                "8000": await probe(r.call, s, q, gold[slug]),
                                "1100": await probe(r.call, s, q, gold[slug], 1100),
                                "wide": await probe(
                                    r.call, s, q, gold[slug], 8000, 20, max_reads=40
                                ),
                            }
                        record["queries"][
                            ("single" if legacy else "mixed") + "_" + variant
                        ] = group
            output[str(layout)] = record
        return output


if __name__ == "__main__":
    if sys.argv[1] == "serve":
        asyncio.run(serve(*sys.argv[2:]))
    else:
        mode, path = sys.argv[1:3]
        data = asyncio.run(
            million(Path(path)) if mode == "million" else medium(Path(path), mode)
        )
        print(json.dumps(data, indent=2))
