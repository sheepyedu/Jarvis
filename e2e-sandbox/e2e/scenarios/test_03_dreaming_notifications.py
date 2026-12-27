"""Drive the sandbox clock through a night and open the morning reminder."""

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
        f"Virtual time reaches {iso}", abs(_timestamp(ctx.state()["clockIso"]) - _timestamp(iso)) < 15
    )


def _trigger(ctx, kind):
    reply = ctx.trigger_dream(kind)
    ctx.check(f"Dreaming accepts {kind}", reply.get("ok") is not False and not reply.get("error"), reply)


def _ids(inbox):
    return {item["id"] for item in inbox["delivered"]}


def run(ctx) -> dict:
    ctx.set_permissions(notifications=True)
    ctx.navigate("jarvis", "review")
    start = datetime.fromisoformat(ctx.meta["default_clock_iso"])
    tomorrow = start + timedelta(days=1)
    _clock(ctx, start.replace(hour=22, minute=0).isoformat())
    _trigger(ctx, "check")
    _trigger(ctx, "noticeCheck")
    ctx.check("Evening review is available", ctx.state()["mode"] == "review")
    ctx.screenshot("01-evening-review")
    evening = ctx.notifications()

    night = tomorrow.replace(hour=1, minute=45)
    _clock(ctx, night.isoformat())
    _trigger(ctx, "check")
    _trigger(ctx, "noticeCheck")
    time.sleep(0.5)  # Delivery may finish on a later MainActor transaction.
    quiet = ctx.notifications()
    ctx.check("No new notification is delivered at 01:45", not (_ids(quiet) - _ids(evening)))
    decision = quiet.get("lastCheck")
    if isinstance(decision, dict):
        decision = decision.get("reason")
    ctx.check("Notification check records quiet hours", "quiet" in str(decision).lower(), decision)
    if "lastCheckAt" in quiet:
        ctx.check(
            "Quiet-hours result belongs to this check",
            abs(_timestamp(quiet["lastCheckAt"]) - night.timestamp()) < 15,
        )
    ctx.metrics["quiet_hours_decision"] = decision

    # Start the click from a different section so a no-op cannot satisfy navigation.
    ctx.navigate("work")
    ctx.check("Work is visible before catch-up", ctx.state()["section"] == "work")
    _clock(ctx, tomorrow.replace(hour=8, minute=30).isoformat())
    _trigger(ctx, "noticeCheck")
    morning = ctx.eventually(
        "Morning catch-up delivers a new notification",
        lambda: [row for row in ctx.notifications()["delivered"] if row["id"] not in _ids(quiet)],
    )
    note = morning[-1]
    ctx.metrics.update(
        evening_count=len(_ids(evening)), quiet_count=len(_ids(quiet)), morning_new=len(morning)
    )
    ctx.check("Reminder includes a title and delivery timestamp", bool(note["title"] and note["at"]))
    ctx.check("Morning notification click accepted", ctx.click_notification(note["id"])["ok"] is True)

    def opened():
        state = ctx.state()
        return state["section"] == "jarvis" and state["mode"] == "dream"

    ctx.eventually("Notification opens the Dreaming desk", opened)
    ctx.screenshot("02-morning-catch-up")
    return ctx.result()
