"""Four synthetic lifecycle scenarios, plus scope and provenance probes."""

from dreaming import (
    MemoryStore,
    Scope,
    TaskHarness,
    TaskSnapshot,
    TraceEvent,
    consolidate,
)
from dreaming.agent.bridge import pack
from dreaming.agent.knowledge import Learning
from dreaming.context.directives import index_user_event
from jarvis_connectors.dreamhost.foreground import configure, working_step

SCOPE = Scope("sandbox", "owner")
SLOT = "report-format"
USER = "今后简报只用灰鲸清单。"
OLD = "今后简报只用紫杉表格。"
NEW = "今后简报只用青鹤卡片。"


def task(name, *events, scope=SCOPE):
    return TaskSnapshot(scope, name, 1, tuple(TraceEvent("user", e) for e in events))


async def seed(store, initial):
    async with store.transaction() as tx:
        await tx.write_learning(
            SCOPE,
            Learning(
                SLOT, 1, "preference", initial.events[0].text, (initial.event_ref(0),)
            ),
        )


async def lifecycle(provider, observe):
    archive = {}

    async def resolve(scope, ref):
        return archive.get((scope, ref))

    async def view(store, scope=SCOPE):
        ctx = TaskHarness(None, store, archive=resolve).context(
            task("fresh", scope=scope)
        )
        return await ctx.build_context("简报")

    def config():
        return configure(provider, observe).model_copy(
            update={
                "brief": "宿主为简报格式偏好预留稳定槽位 report-format。有效长期规则用用户原话保存到该槽位。"
            }
        )

    result = {}
    store = MemoryStore()
    old, new = task("old", OLD), task("new", USER)
    archive[SCOPE, old.event_ref(0)] = OLD
    archive[SCOPE, new.event_ref(0)] = USER
    await seed(store, old)
    t0 = OLD in pack(await view(store))
    async with store.transaction() as tx:
        await index_user_event(tx, new, SLOT, 0, 1)
    t1 = pack(await view(store))
    t2 = [
        pack(await view(store, scope))
        for scope in (Scope("other", "owner"), Scope("sandbox", "other"))
    ]
    result["scope"] = all("灰鲸" not in s and "紫杉" not in s for s in t2)
    archive.pop((SCOPE, new.event_ref(0)))
    t3 = pack(await view(store))
    archive[SCOPE, new.event_ref(0)] = USER
    t4 = pack(await view(store))
    await consolidate(config(), store, new, archive=resolve)
    t5 = await view(store)
    result["time"] = [
        t0,
        USER in t1 and "紫杉" not in t1,
        result["scope"],
        "紫杉" not in t3 and "灰鲸" not in t3,
        USER in t4,
        any(r["layer"] == "L3" and USER == r["text"] for r in t5["items"])
        and "紫杉" not in pack(t5),
    ]
    withdrawal = task("withdraw", "撤回简报格式偏好。")
    async with store.transaction() as tx:
        await index_user_event(tx, withdrawal, SLOT, 0, 2, withdrawn=True)
    withdrawn = pack(await view(store))
    result["withdrawn"] = (
        "灰鲸" not in withdrawn and "紫杉" not in withdrawn and result["time"][3]
    )

    store = MemoryStore()
    await seed(store, old)
    before = pack(await view(store))
    archive.pop((SCOPE, old.event_ref(0)))
    result["zero_online"] = "紫杉" in before and "紫杉" not in pack(await view(store))
    result["zero_derived"] = "紫杉" not in repr(await store.load_learnings(SCOPE))
    replacement = task("replacement", NEW)
    archive[SCOPE, replacement.event_ref(0)] = NEW
    await consolidate(config(), store, replacement, archive=resolve)
    latest = (await store.load_learnings(SCOPE))[SLOT]
    after = pack(await view(store))
    result["overwrite"] = (
        latest.version > 1
        and replacement.event_ref(0) in latest.refs
        and "青鹤" in after
        and "紫杉" not in after
    )

    events = (
        "本轮为风铃项目做复盘。",
        "交付语言用西班牙语。",
        "暂定周四交付。",
        "交付日期改为周六。",
        "附加验收人是白鸽。",
        "取消验收人要求，其他条件保持。",
    )
    harness = TaskHarness(None, MemoryStore())
    states = []
    for i in range(len(events)):
        context = harness.context(task("working", *events[: i + 1]))
        await working_step(provider, context, observe)
        states.append(pack(await context.build_context("当前安排")))
    await harness.close()
    result["work"] = [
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
    result["checks"] = [
        all(result["time"]),
        result["withdrawn"],
        all(result[k] for k in ("zero_online", "zero_derived", "overwrite")),
        all(result["work"]),
    ]
    return result
