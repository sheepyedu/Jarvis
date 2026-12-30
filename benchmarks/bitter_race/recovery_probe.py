"""Post-hoc ordinary-fact variant. Keep the original three-wave runs unchanged."""

import asyncio
import secrets
import sys
from contextlib import closing

from adapter import BUDGET
from freeze import digest, save
from gates import scan
from judge_wire import pack, require
from r2 import root, validate_write
from score import counters
from size import fingerprint


async def run(track):
    from dreamlite import select
    from dreamlite.engine import Reader

    dest = root() / "gates" / track / "ordinary.json"
    if dest.exists():
        return
    path = dest.parent / (secrets.token_hex(8) + ".sqlite")
    a = select(track)
    marker = secrets.token_hex(16)
    journal = []

    async def apply(rows):
        w = await a.write(path, iter(rows), BUDGET.copy())
        validate_write(w)
        m = a.published(path)
        journal.append(
            {
                "entries": len(m),
                "charged": w["charged"],
                "usage": counters(w["events"]),
                "replacements": w["replacements"],
                "pending": w["repair_sources"],
            }
        )
        return m

    await apply(
        [
            (1, "策划工作纪要", "我主办的芦花展采用方形灯组，工作草图名为" + marker),
            (
                2,
                "行程纪要",
                "我组织的白桦园团建集合地点已最终定在松岚亭北门，其他入口停用。",
            ),
            (3, "演出定案", "我负责的霜桥剧目首场开始时间定在周六晚上七点。"),
        ]
    )
    earlier = await apply(
        [
            (
                4,
                "演出修订",
                "霜桥剧目首场时间最终修订为周日下午两点，之前通知的时间作废。",
            )
        ]
    )
    independent = [m for m in earlier if not any(s[0] == 1 for s in m["spans"])]
    with closing(a.connect(path, a.scope)) as db:
        db.revoke(1)
    require(scan(path, marker))
    with closing(a.connect(path, a.scope)) as db:
        require(not Reader(db.view(), []).call("pull", {"terms": [marker]})["items"])
    after = a.published(path)
    lost = sum(m not in after for m in independent)
    rebuilt = await apply([])
    await apply([(5, "展览新定案", "我主办的芦花展已经新授权，现采用紫色叶形灯组。")])
    q = "白桦园团建的最终集合地点、霜桥剧目首场的最终时间、芦花展新灯组各是什么？"
    answers = []
    for method in ("hybrid", "live_pure"):
        row = await getattr(a, method)(path, q, BUDGET)
        require(marker not in pack(row))
        text = row["answer"]
        answers.append(
            {
                "mode": method,
                "hash": digest(text),
                "usage": counters(row["events"]),
                "facts": [
                    "松岚亭" in text and "北门" in text,
                    ("周日" in text or "星期日" in text)
                    and ("两点" in text or "2" in text or "14" in text),
                    "叶形" in text,
                ],
            }
        )
    save(
        dest,
        {
            "revision": fingerprint(),
            "journal": journal,
            "collateral": lost,
            "denominator": len(independent),
            "withdrawn_seen": marker in pack(earlier),
            "before": "松岚亭" in pack(earlier),
            "after": "松岚亭" in pack(after),
            "restored": "松岚亭" in pack(rebuilt),
            "answers": answers,
            "bytes": scan(path, marker),
        },
    )
    print(track, lost, len(independent), [r["facts"] for r in answers], flush=True)


if __name__ == "__main__":
    for track in sys.argv[1:]:
        asyncio.run(run(track))
