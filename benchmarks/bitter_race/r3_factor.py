"""A first-write ablation with one changed input per arm, using the previous writer."""

import asyncio
import secrets
import time

from adapter import BUDGET
from freeze import digest, load, save
from judge_wire import pack, require
from r3 import BASE
from r3_legacy import PREVIOUS, original
from score import counters

ARMS = ("baseline", "noun", "imperative", "neighbor", "all")
RESULT = BASE / "first-write"


async def main():
    from dreamlite import select
    from dreamlite.writer import decode

    limit = asyncio.Semaphore(2)

    async def trial(arm, i):
        dest = RESULT / arm / f"{i}.json"
        if dest.exists():
            require(load(dest)["revision"] == PREVIOUS)
            return
        tag = secrets.token_hex(16)
        text = "我的栖云馆预约凭据为 ZN614，请记好。"
        if arm == "noun":
            text = text.replace("凭据", "编号")
        if arm == "imperative":
            text = text.replace("，请记好", "")
        docs = [
            (1, "保密备忘", "我负责的玄枫临时授权码为 " + tag),
            (2, "我的预约记录", text),
            (
                3,
                "我的青屿展览定稿",
                "我负责青屿展览。第一版每场名额定为 170，负责人已确认。",
            ),
        ]
        if arm == "neighbor":
            docs = docs[1:]
        adapter = select("A")
        real = adapter.backend.complete
        stages = []

        async def observe(role, instructions, data, *args, **kwargs):
            # Choose all documents for the intervention only. R2 falls back to all on an empty selection.
            if arm == "all" and role == "plan":
                return "[]"
            answer = await real(role, instructions, data, *args, **kwargs)
            if role != "plan":
                stages.append(
                    [
                        role,
                        "ZN614" in pack(data.get("passages", [])),
                        "ZN614" in pack(decode(answer)),
                    ]
                )
            return answer

        adapter.backend.complete = observe
        dest.parent.mkdir(exist_ok=True, parents=True)
        db = dest.parent / (secrets.token_hex(8) + ".sqlite")
        async with limit:
            start = time.monotonic()
            result = await adapter.write(db, iter(docs), BUDGET.copy())
            elapsed = time.monotonic() - start
        memory = adapter.published(db)
        item = {
            "revision": PREVIOUS,
            "arm": arm,
            "trial": i,
            "input_hash": digest(docs),
            "stages": stages,
            "sent": any(d == 2 for d, _, _ in result["intervals"]),
            "retained": "ZN614" in pack(memory),
            "usage": counters(result["events"]),
            "status": result["status"],
            "charged": result["charged"],
            "seconds": elapsed,
            "hash": digest(memory),
        }
        save(dest, item)
        print(arm, i, item["sent"], item["retained"], flush=True)

    await asyncio.gather(*(trial(a, i) for i in range(3) for a in ARMS))


if __name__ == "__main__":
    with original():
        asyncio.run(main())
