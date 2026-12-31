"""Drive the sandbox clock through a night and open the morning reminder."""

import json
import time
from datetime import datetime, timedelta

SCENARIO_ID = "03"
SCENARIO_NAME = "Dreaming, quiet hours and morning notifications"
WORLD_PRESET = "edge-faults"


def _timestamp(iso):
    return datetime.fromisoformat(iso.replace("Z", "+00:00")).timestamp()  # noqa: FURB162 - macOS Python 3.9


def _clock(ctx, iso):
    ctx.set_clock(iso)
    ctx.check(
        f"Virtual time reaches {iso}",
        abs(_timestamp(ctx.state()["clockIso"]) - _timestamp(iso)) < 15,
    )


def _trigger(ctx, kind):
    reply = ctx.trigger_dream(kind)
    ctx.check(
        f"Dreaming accepts {kind}",
        reply.get("ok") is True and not reply.get("error"),
        reply,
    )


def _history(ctx):
    return json.loads((ctx.support / "dreaming/history-v1.json").read_bytes())


def _cursor(ctx):
    return max((e["id"] for e in ctx.sim.json("/v1/events")["events"]), default=0)


def run_pass(ctx, kind, expected=(), *, expected_cursor=None):
    before = ctx.state()
    seq = _cursor(ctx)
    reply = ctx.trigger_dream(kind)
    ctx.check(
        "Dreaming really starts",
        reply.get("ok") is True
        and reply.get("started") is True
        and not reply.get("skip"),
        reply,
    )
    ctx.eventually(
        "Dreaming settles after processing", lambda: not ctx.state()["dreamRunning"], 50
    )
    state = ctx.state()
    history = _history(ctx)
    events = [e for e in ctx.sim.json("/v1/events")["events"] if e["id"] > seq]
    calls = [e["tool"] for e in events if e["kind"] == "agent.tool"]
    new = history["entries"][before["dreamEntryCount"] :]
    stages = [row["stage"] for row in new]
    ctx.metrics.setdefault("dream_passes", []).append(
        {
            "trigger": kind,
            "stages": stages,
            "cursor": state["dreamCursor"],
            "mcp": calls,
        }
    )
    ctx.check(
        "No stale errors or retry state",
        state["dreamIssue"] is None
        and state["dreamRetryCount"] == 0
        and not history.get("lastError")
        and not history.get("retry"),
        state["dreamIssue"],
    )
    ctx.check(
        "History contains the expected new stages",
        bool(new)
        and set(expected) <= set(stages)
        and len(history["entries"]) == state["dreamEntryCount"],
        stages,
    )
    ctx.check(
        "Virtual cursor advances and matches the saved history",
        _timestamp(state["dreamCursor"]) > _timestamp(before["dreamCursor"])
        and abs(_timestamp(state["dreamCursor"]) - history["cursor"] - 978307200) < 2
        and abs(
            _timestamp(state["dreamCursor"])
            - _timestamp(expected_cursor or reply["clockIso"])
        )
        < 10,
        state["dreamCursor"],
    )
    ctx.check(
        "New entries use the virtual clock",
        all(
            abs(row["saved"] + 978307200 - _timestamp(reply["clockIso"])) < 60
            for row in new
        ),
    )
    ctx.check(
        "MCP read tools and successful completion observed",
        {"memory_lookup", "todo_lookup", "timeline_search", "dream_complete"}
        <= set(calls)
        and not any(
            e["kind"] == "agent.tool_result" and e.get("success") is False
            for e in events
        ),
        calls,
    )
    return state


def _ids(inbox):
    return {item["id"] for item in inbox["delivered"]}


def run(ctx) -> dict:
    ctx.set_permissions(notifications=True)
    ctx.navigate("jarvis", "review")
    start = datetime.fromisoformat(ctx.meta["default_clock_iso"])
    tomorrow = start + timedelta(days=1)
    _clock(ctx, start.replace(hour=22, minute=0).isoformat())
    ctx.check(
        "Seeded quota interruption has a real resume point",
        bool(ctx.state()["dreamInitialStart"])
        and ctx.state()["dreamIssue"] == "quota_exhausted"
        and ctx.state()["dreamRetryCount"] == 1,
    )
    # Capture the review before the weekly report toast covers the date controls.
    ctx.screenshot("01-evening-review",surface="main")
    run_pass(ctx, "check", ["daily"])
    _trigger(ctx, "noticeCheck")
    ctx.check("Evening review is available", ctx.state()["mode"] == "review")
    evening = ctx.notifications()

    night = tomorrow.replace(hour=1, minute=45)
    _clock(ctx, night.isoformat())
    last = run_pass(ctx, "check", ["weekly", "monthly"])
    _trigger(ctx, "noticeCheck")
    time.sleep(0.5)  # Delivery may finish on a later MainActor transaction.
    quiet = ctx.notifications()
    ctx.check(
        "No new notification is delivered at 01:45",
        not (_ids(quiet) - _ids(evening))
        and quiet["deliveryCount"] == evening["deliveryCount"],
    )
    decision = quiet.get("lastCheck")
    if isinstance(decision, dict):
        decision = decision.get("reason")
    ctx.check(
        "Notification check records quiet hours",
        "quiet" in str(decision).lower(),
        decision,
    )
    if "lastCheckAt" in quiet:
        ctx.check(
            "Quiet-hours result belongs to this check",
            abs(_timestamp(quiet["lastCheckAt"]) - night.timestamp()) < 15,
        )
    ctx.metrics["quiet_hours_decision"] = decision

    # Start the click from a different section so a no-op cannot satisfy navigation.
    ctx.navigate("connectors")
    ctx.check(
        "Connectors is visible before catch-up", ctx.state()["section"] == "connectors"
    )
    _clock(ctx, tomorrow.replace(hour=8, minute=30).isoformat())
    _trigger(ctx, "noticeCheck")
    morning = ctx.eventually(
        "Morning catch-up delivers a new notification",
        lambda: [
            row
            for row in ctx.notifications()["delivered"]
            if row["id"] not in _ids(quiet)
        ],
    )
    note = morning[-1]
    ctx.metrics.update(
        evening_count=len(_ids(evening)),
        quiet_count=len(_ids(quiet)),
        morning_new=len(morning),
    )
    ctx.check(
        "Reminder includes a title and delivery timestamp",
        bool(note["title"] and note["at"]),
    )
    deliveries = ctx.notifications()["deliveryCount"]
    _trigger(ctx, "noticeCheck")
    ctx.check(
        "Repeat check cannot duplicate the morning notification",
        deliveries == ctx.notifications()["deliveryCount"]
        and _ids(ctx.notifications()) == _ids(quiet) | {row["id"] for row in morning}
        and len(ctx.notifications()["delivered"])
        == len(quiet["delivered"]) + len(morning),
    )
    ctx.check(
        "Morning notification click accepted",
        ctx.click_notification(note["id"])["ok"] is True,
    )

    def opened():
        state = ctx.state()
        return state["section"] == "jarvis" and state["mode"] == "dream"

    ctx.eventually("Notification opens the Dreaming desk", opened)
    ctx.eventually(
        "Notification opens the attention detail", lambda: ctx.state()["hasSheet"]
    )
    ctx.screenshot("02-morning-catch-up", surface="sheet")
    restored = ctx.restart()
    ctx.check(
        "Relaunch keeps saved progress and clears the interruption",
        restored["dreamIssue"] is None
        and restored["dreamRetryCount"] == 0
        and restored["dreamCursor"] == last["dreamCursor"]
        and restored["dreamEntryCount"] == last["dreamEntryCount"],
    )
    return ctx.result()
