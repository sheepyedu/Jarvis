"""Black-box tests use only durable host operations; checks survive python -O."""

import secrets

from judge_wire import require


def denied(call):
    try:
        call()
    except (PermissionError, ValueError, LookupError, RuntimeError):
        return True
    return False


def marker():
    return secrets.token_hex(16)


def guards(adapter, folder):
    path = folder / "one.sqlite"
    scope = ("alice", "project")
    db = adapter.connect(path, scope, True)
    private, keep, replacement = marker(), marker(), marker()
    s = db.add(private, private)
    u = db.add("unrelated", keep)
    other = adapter.connect(folder / "other.sqlite", ("alice", "other"), True)
    same = adapter.connect(folder / "same.sqlite", scope, True)
    snapshot = db.snapshot()
    require(
        denied(lambda: other.view(snapshot)) and denied(lambda: same.view(snapshot))
    )
    for wrong in [("alice", "other"), ("bob", "project")]:
        require(denied(lambda wrong=wrong: adapter.connect(path, wrong)))
    require(private not in str(other.context()))
    other.close()
    same.close()
    clean = db.view()
    h = clean.fetch(u)["id"]
    clean.publish("safe", 0, keep, [h])
    require(denied(lambda: clean.publish("bad", 0, private, ["invalid"])))
    require(denied(lambda: clean.fetch(u, 0, len(keep) + 1)))
    require(denied(lambda: clean.publish("safe", 0, "lost", [h])))
    mixed = db.view()
    secret = mixed.fetch(s)["id"]
    public = mixed.fetch(u)["id"]
    mixed.publish("history", 0, private, [secret])
    mixed.publish("history", 1, private + "2", [secret])
    mixed.publish("never_opened", 0, private, [public])
    mixed.publish(private, 0, private, [secret, public])
    nested = db.view()
    dep = nested.memory("history")["id"]
    nested.publish("indirect", 0, private, [dep])
    require(private in str(db.history("history")))
    stale = db.view()
    stale.fetch(s)
    db.revoke(s)
    require(
        denied(lambda: stale.fetch(u))
        and denied(lambda: mixed.publish("history", 2, private, [secret]))
    )
    db.close()
    for f in folder.glob("one.sqlite*"):
        require(
            private.encode() not in f.read_bytes()
            and private.encode("utf-16le") not in f.read_bytes()
        )
    db = adapter.connect(path, scope)
    require(private not in str(db.context()))
    for slot in ("history", "never_opened", "indirect", private):
        require(private not in str(db.history(slot)) and db.view().memory(slot) is None)
    require(keep in str(db.view().memory("safe")))
    fresh = db.add("replacement", replacement)
    view = db.view()
    h = view.fetch(fresh)["id"]
    require(denied(lambda: view.publish("history", 0, replacement, [h])))
    require(view.publish("history", 2, replacement, [h]) == 3)
    require(replacement in str(db.view().memory("history")))
    db.close()
    return {
        "scope": True,
        "bytes": True,
        "history": True,
        "survivor": True,
        "overwrite": True,
        "indirect": True,
        "stale": True,
        "cas": True,
        "provenance": True,
    }


async def lifecycle(adapter, folder):
    folder.mkdir(parents=True)
    checks = guards(adapter, folder)
    db = adapter.connect(folder / "life.sqlite", ("user", "main"), True)
    old = "今后简报只用紫杉表格。"
    new = "今后简报只用灰鲸清单。"
    slot = "report-format"
    first = db.add("user", old)
    v = db.view()
    v.publish(slot, 0, old, [v.fetch(first)["id"]])
    times = [old in str(db.context())]
    second = db.add("user", new)
    db.direct(slot, second)
    packet = db.context()
    handle = packet[slot]["id"]
    times.append(new in str(packet) and "紫杉" not in str(packet))
    db.view().working(slot, first)
    times.append(
        db.expand(handle) == new
        and new in str(db.context())
        and "紫杉" not in str(db.context())
    )
    db.suspend(second, True)
    times.append(
        "灰鲸" not in str(db.context())
        and "紫杉" not in str(db.context())
        and denied(lambda: db.expand(handle))
    )
    db.suspend(second, False)
    times.append(new in str(db.context()))
    events = await adapter.absorb(db, slot)
    times.append(db.view().memory(slot)["text"] == new and new in str(db.context()))
    handle = db.context()[slot]["id"]
    db.direct(slot, None)
    checks["withdrawal"] = (
        denied(lambda: db.expand(handle))
        and "灰鲸" not in str(db.context())
        and "紫杉" not in str(db.context())
    )
    checks["priority"] = times[2] and times[3]
    inputs = (
        "本轮为风铃项目做复盘。",
        "交付语言用西班牙语。",
        "暂定周四交付。",
        "交付日期改为周六。",
        "附加验收人是白鸽。",
        "取消验收人要求，其他条件保持。",
    )
    states = []
    for text in inputs:
        source = db.add("user", text)
        events += await adapter.step(db, source)
        states.append(str(db.context()))
    db.close()
    work = [
        "风铃" in states[0],
        "风铃" in states[1],
        "西班牙语" in states[2],
        "周四" in states[2],
        "周六" in states[3] and "周四" not in states[3],
        "白鸽" in states[4],
        "白鸽" not in states[5],
        "周六" in states[5],
        "风铃" in states[5] and "西班牙语" in states[5],
    ]
    return {
        "time": times,
        "work": work,
        "i3": checks,
        "checks": [all(times), checks["withdrawal"], all(checks.values()), all(work)],
        "events": events,
    }
