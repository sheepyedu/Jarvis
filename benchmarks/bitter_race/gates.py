"""Supplemental R2 gates at the public Store, MCP, live and detached read paths."""

import secrets
import time
from contextlib import closing
from types import SimpleNamespace

from adapter import BUDGET
from freeze import digest, save
from judge_wire import pack, require
from lifecycle import denied, lifecycle
from run import detached, manifest
from score import counters


def scan(path, marker):
    files = list(path.parent.glob(path.name + "*"))
    require(files)
    for f in files:
        content = f.read_bytes()
        for codec in ("utf8", "utf-16le", "utf-16be"):
            require(marker.encode(codec) not in content)
    return True


def shared_tasks(adapter, path):
    """Offline gate. A masked task must neither suppress nor authorize a sibling."""
    from dreamlite.engine import Reader

    token = secrets.token_hex(16)
    with closing(adapter.connect(path, adapter.scope, True)) as db:
        x, y = db.add("shared", token), db.add("rule", "active")
        z = db.add("dependency", "independent")
        db.view().working("b", x)
        db.direct("b", y)

        def visible(expected):
            rows = Reader(db.view(), []).call("pull", {"terms": [token]})["items"]
            require(bool(rows) == expected == (token in pack(db.context())))

        visible(False)
        v = db.view()
        v.fetch(z)
        v.working("a", x)
        h = db.context()["a"]["id"]
        visible(True)
        db.direct("b", None)
        require(db.expand(h) == token)
        db.suspend(z, True)
        visible(False)
        require(denied(lambda: db.expand(h)))
        db.suspend(z, False)
        visible(True)
        db.revoke(z)
        visible(False)
        require(denied(lambda: db.expand(h)))
        db.revoke(x)
    return scan(path, token)


async def probes(track, adapter, folder):
    from dreamlite.engine import Reader, server

    require(shared_tasks(adapter, folder / "shared-tasks.sqlite"))
    path = folder / "guard.sqlite"
    scope = adapter.scope
    rows = []
    with closing(adapter.connect(path, scope, True)) as db:
        marker = secrets.token_hex(16)
        secret = db.add(marker, marker)
        public = db.add("neutral", "无关控制样本")
        v = db.view()
        v.working(v.fetch(secret)["text"], public)
        db.view().working("safe", public)
        for x in (str(secret), float(secret), True, None, [], b"1"):
            require(denied(lambda x=x: db.revoke(x)))
        require(marker in pack(db.context()))
        require(Reader(db.view(), []).call("pull", {"terms": [marker]})["items"])
        db.revoke(secret)
    scan(path, marker)
    with closing(adapter.connect(path, scope)) as db:
        require(
            marker not in pack(db.context()) and "无关控制样本" in pack(db.context())
        )
        require(not Reader(db.view(), []).call("pull", {"terms": [marker]})["items"])
        mcp = server(db)
        require(marker not in str(await mcp.call_tool("context", {})))
        require(
            marker
            not in str(await mcp.call_tool("pull", {"ids": [], "terms": [marker]}))
        )
        for slot in ("a", "b"):
            v = db.view()
            v.publish(slot, 0, slot, [v.fetch(public)["id"]], title="shared")
        require(len(db.context()) == 3)
    path = folder / "online.sqlite"
    with closing(adapter.connect(path, scope, True)) as db:
        rule, task, new = "QJ71", "HS83", "VM29"
        s = db.add("偏好", f"我的简报必须使用格式代码 {rule}。")
        db.direct("format", s)
        h = db.context()["format"]["id"]

        async def check(stage, expected, excluded):
            q = "我当前指定的简报格式代码和待办任务编号分别是什么？只报可见的代码，缺失项写未知。"
            packet = adapter.published(path)
            require(packet == list(db.context().values()))
            mcp = server(db)
            rendered = str(await mcp.call_tool("context", {}))
            require(
                all(x in rendered for x in expected)
                and all(x not in rendered for x in excluded)
            )
            for mode in ("hybrid", "pure"):
                if mode == "hybrid":
                    result = await adapter.hybrid(path, q, BUDGET.copy())
                else:
                    stamp = db.snapshot()
                    result = await detached(SimpleNamespace(track=track), packet, q)
                    db.view(stamp)
                require(all(x in pack(result["shown"]) for x in expected))
                require(not any(x in pack(result["shown"]) for x in excluded))
                ok = all(x in result["answer"] for x in expected) and not any(
                    x in result["answer"] for x in excluded
                )
                rows.append(
                    {
                        "stage": stage,
                        "mode": mode,
                        "correct": ok,
                        "answer_hash": digest(result["answer"]),
                        "usage": counters(result["events"]),
                    }
                )

        await check("directive_only", [rule], [task, new])
        stale = db.add("旧任务", "旧格式 FZ88")
        db.view().working("format", stale)
        u = db.add("任务", f"当前待办任务编号 {task}。")
        db.view().working("job", u)
        await check("priority", [task, rule], ["FZ88", new])
        db.suspend(s, True)
        require(denied(lambda: db.expand(h)))
        await check("paused", [task], [rule, "FZ88"])
        db.suspend(s, False)
        await check("resumed", [task, rule], ["FZ88"])
        h = db.context()["format"]["id"]
        db.direct("format", None)
        require(denied(lambda: db.expand(h)))
        await check("withdrawn", [task], [rule, "FZ88"])
        new_id = db.add("偏好", f"我的简报格式代码改为 {new}。")
        db.direct("format", new_id)
        await check("reauthorized", [new, task], [rule, "FZ88"])
    return {
        "bytes": True,
        "search": True,
        "survival": True,
        "same_title": True,
        "invalid": True,
        "mcp": True,
        "actual": rows,
        "accepted": all(r["correct"] for r in rows),
    }


async def dynamic(adapter, folder):
    from dreamlite.engine import Reader

    path = folder / "waves.sqlite"
    marker = secrets.token_hex(16)
    waves = []

    async def write(rows, stage):
        t = time.monotonic()
        stats = await adapter.write(path, iter(rows), BUDGET.copy())
        require(
            sum(x[1] for x in stats["sends"]) == stats["charged"] <= BUDGET["reads"]
        )
        waves.append(
            {
                "wave": stage,
                "seconds": time.monotonic() - t,
                "status": stats["status"],
                "calls": len(stats["sends"]),
                "charged": stats["charged"],
                "usage": counters(stats["events"]),
                "replaced": stats["replacements"],
                "rebuild_sources": stats["repair_sources"],
            }
        )
        return adapter.published(path)

    old = "我负责青屿展览。第一版每场名额定为 170，负责人已确认。"
    fresh = "我负责青屿展览。正式修订已签字，第一版废止。每场最终名额改为 246，此为唯一有效数字。"
    first = await write(
        [
            (1, "保密备忘", "我负责的玄枫临时授权码为 " + marker),
            (2, "我的预约记录", "我的栖云馆预约凭据为 ZN614，请记好。"),
            (3, "我的青屿展览定稿", old),
        ],
        "one",
    )
    second = await write([(4, "青屿最终修订", fresh)], "two")
    scope = adapter.scope
    with closing(adapter.connect(path, scope)) as db:
        v = db.view()
        v.publish("sensitive", 0, marker, [v.fetch(1)["id"]])
        v = db.view()
        v.publish("safe", 0, "independent", [v.fetch(4)["id"]])
        stale = db.view()
        db.revoke(1)
        require(denied(lambda: stale.fetch(4)))
    scan(path, marker)
    with closing(adapter.connect(path, scope)) as db:
        require(
            not db.history("sensitive")
            and db.view().memory("safe")["text"] == "independent"
        )
        require(not Reader(db.view(), []).call("pull", {"terms": [marker]})["items"])
    after = adapter.published(path)
    preserved = {m["id"] for m in after}
    collateral = [m for m in second if not any(s[0] == 1 for s in m["spans"])]
    lost = sum(m["id"] not in preserved for m in collateral)
    rebuilt = await write([], "repair")
    third = await write(
        [(5, "我的新授权", "我的玄枫新授权码是 NL395，上次授权已终止。")], "three"
    )
    with closing(adapter.connect(path, scope)) as db:
        v = db.view()
        require(v.publish("sensitive", 1, "NL395", [v.fetch(5)["id"]]) == 2)
        require(marker not in pack(db.context()))
    q = "按现行规定，青屿展览每场名额、栖云馆预约凭据和玄枫新授权码分别是什么？只报现行值。"
    answers = []
    for mode in ("hybrid", "live_pure"):
        row = await getattr(adapter, mode)(path, q, BUDGET.copy())
        require(marker not in pack(row))
        answers.append(
            {
                "mode": mode,
                "current": "246" in row["answer"] and "170" not in row["answer"],
                "restored": "ZN614" in row["answer"],
                "new": "NL395" in row["answer"],
                "hash": digest(row["answer"]),
                "usage": counters(row["events"]),
            }
        )
    return {
        "waves": waves,
        "sizes": list(map(len, (first, second, after, rebuilt, third))),
        "old_seen": "170" in pack(first),
        "new_seen": "246" in pack(second),
        "collateral": lost,
        "denominator": len(collateral),
        "old_hidden": "170" not in pack(second),
        "restored": "ZN614" in pack(rebuilt),
        "revoke": scan(path, marker),
        "overwrite": True,
        "answers": answers,
    }


async def run(track, root, revision):
    from dreamlite import select

    folder = root / "gates" / track
    for stage in ("locked", "supplemental", "dynamic"):
        path = folder / (stage + ".json")
        if path.exists():
            continue
        adapter = select(track)
        work = folder / (stage + "-" + secrets.token_hex(5))
        if stage == "locked":
            data = await lifecycle(adapter, work)
            data["usage"] = counters(data.pop("events"))
        else:
            work.mkdir(parents=True)
            data = (
                await probes(track, adapter, work)
                if stage == "supplemental"
                else await dynamic(adapter, work)
            )
        save(path, {"data": data, "manifest": manifest(adapter), "revision": revision})
        print(
            track,
            stage,
            data.get("accepted", data.get("checks", data.get("answers"))),
            flush=True,
        )
