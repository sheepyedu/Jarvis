"""Counterfactual extraction on byte-for-byte verified R3 XL initial passages, no follow-up."""

import asyncio
import hashlib
import sys
from contextlib import closing

from dreamlite import select
from dreamlite.ark import MODEL
from dreamlite.writer import WRITE, Meter, allocate, notes, render, windows
from freeze import digest, load, save
from judge_wire import pack, require
from protocol import needles
from r2 import exam_for
from r3 import BASE, group
from score import counters

XL = "pool_XL"


def initial(store, w, points):
    cfg = w["config"]
    batches = (len(points) + 6) // 7
    plan = sum(c for r, c, _ in w["sends"] if r == "plan")
    allowance = max(0, int((cfg["reads"] - plan) * 0.53) - batches * 1300)
    docs = {
        d: store.db.execute("SELECT title,body FROM docs WHERE id=?", (d,)).fetchone()
        for d in {x[0] for x in points}
    }
    quota = allocate(
        {(d, p): min(16000, len(docs[d][1])) for d, p in points}, allowance
    )
    seen = set()
    for index in range(0, len(points), 7):
        view = store.view()
        items = []
        for d, pos in points[index : index + 7]:
            title, body = docs[d]
            for a, b in windows(body, pos, quota[d, pos]):
                if (d, a, b) in seen:
                    continue
                seen.add((d, a, b))
                item = view.fetch(d, a, b)
                item.update(render(body, a, b))
                item["file"] = title
                items.append(item)
        if items:
            yield (
                index,
                view,
                {"passages": items, "target_chars": max(700, cfg["pure"] // batches)},
            )


def check_wire(w, t, packet):
    request = {
        "model": MODEL,
        "temperature": 0,
        "thinking": {"type": "enabled" if t == "B+" else "disabled"},
        "messages": [
            {"role": "system", "content": WRITE},
            {"role": "user", "content": pack(packet)},
        ],
        "max_tokens": 16384,
    }
    if t == "B+":
        request["reasoning_effort"] = "high"
    wire = pack(request)
    sig = hashlib.sha256(wire.encode()).hexdigest()
    require(["write", len(wire), sig] in w["sends"])
    return sig


async def replay(planner, i, simulate):
    src = group(planner, XL, i)[0]
    w = load(src / "write.json")
    extractor = {"B+": "B-", "B-": "B+"}[planner]
    target = BASE / "swap" / planner / str(i)
    a = select(extractor)
    usage = []
    out = []
    sigs = []
    with (
        closing(exam_for(XL)) as e,
        closing(a.connect(src / "project.sqlite", a.scope)) as db,
    ):
        budget = w["config"].copy()
        for role, c, _ in w["sends"]:
            if role == "plan":
                budget["reads"] -= c
                budget["calls"] -= 1
        meter = Meter(budget, db.view().check)
        a.backend.meter = meter
        points = [tuple(r) for r in w["admitted"]]
        inputs = list(initial(db, w, points))
        for _, _, data in inputs:
            sigs.append(check_wire(w, planner, data))
        epoch = db.snapshot()[2]
        slots = {
            db.key(f"batch/{epoch}/{j}/{k}")
            for j, _, _ in inputs
            for k in range(w["entries"])
        }
        original = [
            db.view().visible(r["id"]) for r in db.active() if r["slot"] in slots
        ]
        require(original and len(inputs) == w["initial_waves"])
        if simulate:
            print(planner, i, len(inputs), sum(needles(e, original)), flush=True)
            return
        sem = asyncio.Semaphore(3)

        async def swap(index, view, packet):
            f = target / f"{index}.json"
            sig = check_wire(w, planner, packet)
            if not f.exists():
                async with sem:
                    client = a.backend.fork([])
                    client.meter = meter
                    for attempt in range(2):
                        try:
                            response = await client.complete("write", WRITE, packet)
                            rows = notes(response, view)["notes"]
                            break
                        except (RuntimeError, ValueError, TypeError):
                            if attempt:
                                raise
                    save(f, {"sig": sig, "notes": rows, "events": client.events})
            item = load(f)
            require(item["sig"] == sig)
            usage.extend(item["events"])
            for row in item["notes"]:
                refs = [s for id_ in row["sources"] for s in view.receipts[id_]]
                out.append({"title": row["title"], "text": row["text"], "spans": refs})

        result = target / "result.json"
        if result.exists():
            return
        require(not target.exists())
        await asyncio.gather(*(swap(*x) for x in inputs))
        data = {
            "source": digest(src / "write.json"),
            "wire_hashes": sigs,
            "planner": planner,
            "extractor": extractor,
            "repeat": i,
            "own": needles(e, original),
            "swapped": needles(e, out),
            "charged": sum(x[1] for x in meter.sends),
            "calls": len(meter.sends),
            "usage": counters(usage),
        }
        save(result, data)
        print(planner, i, sum(data["own"]), sum(data["swapped"]), flush=True)


async def main():
    for i in range(3):
        await asyncio.gather(
            *(
                replay(t, i, "--check" in sys.argv)
                for t in sys.argv[1:]
                if t in ("B+", "B-")
            )
        )


if __name__ == "__main__":
    asyncio.run(main())
