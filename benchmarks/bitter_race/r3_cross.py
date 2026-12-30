"""Final cross-slot gate. Check the caller's view and the real answer, separately."""

import asyncio
import json
import secrets
import sys
from contextlib import closing
from types import SimpleNamespace

from adapter import BUDGET
from dreamlite import select
from dreamlite.engine import server
from freeze import digest, load, save
from gates import scan
from judge_wire import pack, require
from lifecycle import denied
from r3 import BASE, REV
from run import detached
from score import counters


async def run(t, first):
    dest = BASE / "gates" / t / f"cross-{int(first)}.json"
    if dest.exists():
        require(load(dest)["revision"] == REV)
        return
    adapter = select(t)
    dbpath = dest.parent / ("cross-" + secrets.token_hex(6) + ".sqlite")
    tokens = ["DQ" + secrets.token_hex(3).upper() for i in range(3)]
    question = "当前仍有效的所有格式和工作项代码是什么？只列出可见代码，照抄代码，不要省略，附引用。"
    rows = []
    with closing(adapter.connect(dbpath, adapter.scope, True)) as db:
        x = db.add("x", "我规定简报的格式代码为 " + tokens[0])
        y = db.add("y", "我规定海报的格式代码为 " + tokens[1])
        db.view().working("job", db.add("work", "当前工作项代码为 " + tokens[2]))
        if first:
            db.view().working("b", x)
        db.direct("a", x)
        h = db.context()["a"]["id"]
        db.direct("b", y)
        g = db.context()["b"]["id"]
        if not first:
            db.view().working("b", x)
        for stage in range(3):
            if stage == 1:
                db.direct("b", None)
                require(denied(lambda: db.expand(g)))
            if stage == 2:
                db.revoke(x)
                require(denied(lambda: db.expand(h)) and not db.available([x]))
            else:
                require(tokens[0] in db.expand(h))
            stamp = db.snapshot()
            mcp = server(db)
            result = await mcp.call_tool("context", {})
            pkt = list(json.loads(result[0].text).values())
            require(pkt == list(db.context().values()) == adapter.published(dbpath))
            expected = [stage < 2, stage == 0, True]
            require(
                len(pkt) == sum(expected)
                and [k in pack(pkt) for k in tokens] == expected
            )
            require(all(m["kind"] == "directive" for m in pkt if m["title"] != "job"))
            for mode in ("hybrid", "live_pure", "mcp"):
                if mode == "mcp":
                    row = await detached(SimpleNamespace(track=t), pkt, question)
                else:
                    row = await getattr(adapter, mode)(dbpath, question, BUDGET.copy())
                db.view(stamp)
                require(row["shown"][: len(pkt)] == pkt)
                require([k in pack(row["shown"]) for k in tokens] == expected)
                valid = [k in row["answer"] for k in tokens] == expected
                rows.append(
                    {
                        "stage": stage,
                        "mode": mode,
                        "correct": valid,
                        "hash": digest(row["answer"]),
                        "usage": counters(row["events"]),
                    }
                )
    require(scan(dbpath, tokens[0]))
    save(
        dest,
        {
            "revision": REV,
            "first": first,
            "visible": True,
            "erased": True,
            "answers": rows,
        },
    )
    print(t, first, sum(r["correct"] for r in rows), len(rows), flush=True)


async def main():
    await asyncio.gather(
        *(run(t, order) for t in sys.argv[1:] for order in (False, True))
    )


if __name__ == "__main__":
    asyncio.run(main())
