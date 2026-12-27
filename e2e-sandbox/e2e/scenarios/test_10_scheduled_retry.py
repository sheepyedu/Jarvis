"""Simulated provider quota failure with the real automatic retry policy."""

from datetime import datetime, timedelta

from e2e.scenarios.test_03_dreaming_notifications import (
    _cursor,
    _history,
    _timestamp,
    run_pass,
)

SCENARIO_ID = "10"
SCENARIO_NAME = "Scheduled quota backoff, restart and resume"
WORLD_PRESET = "daily-rich"


def run(ctx):
    initial = ctx.state()
    ctx.check(
        "Clean history",
        initial["dreamIssue"] is None and initial["dreamRetryCount"] == 0,
    )
    at = datetime.fromisoformat(ctx.meta["default_clock_iso"]) + timedelta(hours=2)
    ctx.set_clock(at.isoformat())
    ctx.set_agent_mode(fault="quota")
    begin = _cursor(ctx)
    reply = ctx.trigger_dream()
    ctx.check("Interrupted pass starts", reply.get("started") is True, reply)
    ctx.eventually(
        "Quota failure reaches the scheduler",
        lambda: not ctx.state()["dreamRunning"],
        35,
    )
    state = ctx.state()
    history = _history(ctx)
    events = [e for e in ctx.sim.json("/v1/events")["events"] if e["id"] > begin]
    ctx.check(
        "Provider returned a real fixture error before any completion",
        any(e["kind"] == "agent.exec" for e in events)
        and not any(e.get("tool") == "dream_complete" for e in events),
    )
    ctx.check(
        "Quota interruption persists and schedules one retry",
        state["dreamIssue"] == "quota_exhausted"
        and state["dreamRetryCount"] == 1
        and history["lastError"] == state["dreamIssue"]
        and history["retry"]["count"] == 1,
        state["dreamIssue"],
    )
    ctx.check(
        "Failed pass never advances the cursor or commits partial entries",
        state["dreamCursor"] == initial["dreamCursor"]
        and state["dreamEntryCount"] == initial["dreamEntryCount"],
    )
    due = state["dreamNextTrigger"]
    ctx.check("Retry is in the future", _timestamp(due) > _timestamp(state["clockIso"]))
    restored = ctx.restart()
    ctx.check(
        "Retry deadline and quota interruption survive restart",
        restored["dreamNextTrigger"] == due
        and restored["dreamIssue"] == state["dreamIssue"]
        and restored["dreamCursor"] == initial["dreamCursor"],
    )
    ctx.set_agent_mode(fault=None)
    ctx.set_clock((datetime.fromisoformat(due) - timedelta(minutes=1)).isoformat())
    seq = _cursor(ctx)
    early = ctx.trigger_dream("scheduledCheck")
    ctx.check(
        "Before the deadline no model call starts",
        early["started"] is False
        and early["skip"] == "not_due"
        and not any(
            e["id"] > seq and e["kind"] == "agent.exec"
            for e in ctx.sim.json("/v1/events")["events"]
        ),
        early,
    )
    ctx.set_clock((datetime.fromisoformat(due) + timedelta(seconds=2)).isoformat())
    # Retry resumes the original interval. The backoff is not extra coverage.
    resolved = run_pass(ctx, "scheduledCheck", expected_cursor=at.isoformat())
    second = ctx.trigger_dream("scheduledCheck")
    ctx.check(
        "Same instant cannot replay the successful interval",
        second["started"] is False
        and not ctx.state()["dreamRunning"]
        and ctx.state()["dreamEntryCount"] == resolved["dreamEntryCount"],
        second,
    )
    ctx.metrics["retry_due"] = due
    return ctx.result()
