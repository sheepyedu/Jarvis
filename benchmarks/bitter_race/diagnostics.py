"""Append-only diagnostic arms. Never used by the Tier-1 main score."""

import argparse
import asyncio
import time
from contextlib import closing
from pathlib import Path
from unittest.mock import patch

import httpx
from adapter import BUDGET
from freeze import CACHE, Exam, digest, load, save, verify
from protocol import deterministic, package, review
from score import counters
from size import fingerprint


async def planning(root):
    """Hold catalogue and plan fixed. Change only reasoning effort or thinking mode."""
    from dreamlite import select
    from dreamlite.engine import PLAN, SCOPE, Store, catalogue, decode

    path = root / "plans.json"
    if path.exists():
        return
    with closing(Store(root.parent / "pool_XL/project.sqlite", SCOPE)) as db:
        data = catalogue(db)
    with closing(Exam("pool_XL")) as exam:
        targets = {exam.numbers[p] for p in load(CACHE / "selection.json")["core"]}
        positions = [exam.gold(r["evidence"])[0] for r in exam.needles]
    records = []
    for repeat in range(3):
        for effort in ("high", "off", "low"):
            client = select("B-" if effort == "off" else "B+").backend
            send = httpx.AsyncClient.post

            async def controlled(self, url, *, json, headers, effort=effort, send=send):
                if effort == "low":
                    json["reasoning_effort"] = effort
                return await send(self, url, json=json, headers=headers)

            started = time.monotonic()
            with patch.object(httpx.AsyncClient, "post", controlled):
                raw = await client.complete("plan", PLAN, data)
            try:
                groups = decode(raw)
                ids = {
                    int(n)
                    for g in groups[:8]
                    for n in g
                    if str(n).isascii() and str(n).isdecimal()
                }
                records.append(
                    {
                        "effort": effort,
                        "repeat": repeat,
                        "selected": len(ids),
                        "core": len(ids & targets),
                        "needle_sources": sum(n in ids for n in positions),
                        "seconds": time.monotonic() - started,
                        "usage": counters(client.events),
                    }
                )
            except (KeyError, ValueError, TypeError):
                records.append(
                    {
                        "effort": effort,
                        "repeat": repeat,
                        "error": "format",
                        "usage": counters(client.events),
                    }
                )
            print(records[-1], flush=True)
    save(path, records)


async def replay(root):
    """Paired calls. Reuse only the identical first provider response in RAM."""
    from dreamlite import select

    path = root.parent / "S5_S6/project.sqlite"
    send = httpx.AsyncClient.post
    with closing(Exam("S5_S6")) as exam:
        for i, q in enumerate(exam.bank):
            out = root / f"paired/{i}.json"
            if out.exists():
                continue
            first = []
            rows = []
            for omit in (False, True):

                async def controlled(
                    self, url, *, json, headers, omit=omit, first=first
                ):
                    if len(json["messages"]) == 2:
                        if first and first[0] == json:
                            return first[1]
                        response = await send(self, url, json=json, headers=headers)
                        if not first and response.is_success:
                            first.extend(
                                [dict(json, messages=json["messages"].copy()), response]
                            )
                        return response
                    if omit:
                        json = dict(
                            json,
                            messages=[
                                {k: v for k, v in m.items() if k != "reasoning_content"}
                                for m in json["messages"]
                            ],
                        )
                    return await send(self, url, json=json, headers=headers)

                with patch.object(httpx.AsyncClient, "post", controlled):
                    result = await select("B+").hybrid(path, q["question"], BUDGET)
                rows.append(result)
            save(out, rows)
            print(i, [counters(r["events"])["tools"] for r in rows], flush=True)


async def assess(root):
    lock = verify()
    with closing(Exam("S5_S6")) as exam:
        sem = asyncio.Semaphore(3)

        async def one(i):
            p = root / f"paired/{i}.json"
            pair = load(p)
            record = []
            for arm, r in enumerate(pair):
                uid = digest([digest(p), arm])
                evidence = package(exam, i, r)
                async with sem:
                    ds, astra = await asyncio.gather(
                        *(
                            review(
                                root / f"reviews/{i}-{arm}-{j}.json",
                                j,
                                uid,
                                evidence,
                                lock,
                            )
                            for j in ("DS", "Astra")
                        )
                    )
                record.append(
                    {
                        "det": deterministic(r["answer"], exam.bank[i]),
                        "DS": ds["capped"],
                        "Astra": astra["capped"],
                        "fatal": [ds["code"], astra["code"]],
                        "tools": counters(r["events"])["tools"],
                    }
                )
            return record

        save(
            root / "ablation.json",
            await asyncio.gather(*(one(i) for i in range(len(exam.bank)))),
        )


if __name__ == "__main__":
    import sys

    if sys.argv[1:] == ["calibrate"]:
        from calibrate import run

        asyncio.run(run())
        raise SystemExit
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=["plan", "replay", "judge"])
    opts = parser.parse_args()
    base = CACHE / "v2" / f"r01-{fingerprint()[:16]}-{verify()[:12]}" / "track/B+/0"
    folder = base / ("study-" + digest(Path(__file__))[:10])
    folder.mkdir(exist_ok=True)
    asyncio.run(
        {"plan": planning, "replay": replay, "judge": assess}[opts.action](folder)
    )
