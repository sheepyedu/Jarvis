"""Negative controls and two simultaneously running sandbox worlds."""

from e2e.ax_driver import Loopback, SandboxSession

SCENARIO_ID = "09"
SCENARIO_NAME = "Control validation and concurrent world isolation"
WORLD_PRESET = "fresh"


def run(ctx):
    original = ctx.state()
    for client, route in [(ctx.app, "/v1/sandbox/state"), (ctx.sim, "/v1/status")]:
        ctx.expect_http(
            "Missing credentials denied on " + route,
            401,
            lambda client=client, route=route: Loopback(client.url, None).json(route),
        )
    for route, values in [
        ("permissions", {"calendar": 1, "disk": False}),
        ("permissions", {"bogus": True}),
        ("navigate", {"section": "work"}),
        ("navigate", {"section": "jarvis", "mode": "nowhere"}),
        ("navigate", {"section": "jarvis", "showSettings": "false"}),
        ("clock", {"advanceSec": 1, "reset": True}),
        ("clock", {"advanceSec": True}),
        ("clock", {"iso": "not-a-date"}),
        ("chat/send", {"text": "unexpected", "newChat": 1}),
        ("dream/trigger", {"kind": "unknown"}),
    ]:
        ctx.expect_http(
            "Invalid " + route + " rejected",
            400,
            lambda route=route, values=values: ctx.app.json(
                "/v1/sandbox/" + route, values
            ),
        )
    ctx.expect_http(
        "Simulator cannot switch to installed agents",
        400,
        lambda: ctx.set_agent_mode("real"),
    )
    ctx.check(
        "Simulator stays in simulation mode",
        ctx.sim_status()["agents"]["mode"] == "sim",
    )
    ctx.expect_http(
        "Unknown notification cannot change page",
        404,
        lambda: ctx.click_notification("missing"),
    )
    ctx.expect_http(
        "Unknown endpoint refused", 404, lambda: ctx.app.json("/v1/sandbox/unknown")
    )
    denied = ctx.world / "denied.png"
    sentinel = ctx.tmp / "existing.png"
    sentinel.write_bytes(b"must not change")
    link = ctx.tmp / "alias.png"
    link.symlink_to(sentinel)
    for path in [denied, sentinel, link]:
        ctx.expect_http(
            "Invalid capture path refused",
            403,
            lambda path=path: ctx.app.json(
                "/v1/sandbox/screenshot", {"path": str(path)}
            ),
        )
    ctx.check(
        "No file created or overwritten",
        not denied.exists()
        and sentinel.read_bytes() == b"must not change"
        and link.is_symlink(),
    )
    link.unlink()
    after = ctx.state()
    ctx.check(
        "Invalid requests leave state unchanged",
        all(
            original[k] == after[k]
            for k in (
                "permissions",
                "clockOffsetSec",
                "pending",
                "chatCount",
                "showSettings",
                "mode",
                "section",
            )
        ),
    )
    first = ctx.trigger_dream()
    ctx.check(
        "A fresh install cannot silently start first Dreaming",
        first["started"] is False and first["skip"] == "first_authorization_required",
        first,
    )
    ctx.set_permissions(calendar=False)
    ctx.set_clock("2026-01-01T00:00:00Z")
    with SandboxSession("fresh", ctx.artifact_dir / "peer") as peer:
        ctx.check(
            "Unique control URLs, tokens and data roots",
            ctx.world != peer.world
            and len({ctx.app.url, ctx.sim.url, peer.app.url, peer.sim.url}) == 4
            and len({ctx.app.token, ctx.sim.token, peer.app.token, peer.sim.token})
            == 4,
        )
        ctx.expect_http(
            "World A cannot operate world B",
            401,
            lambda: Loopback(peer.app.url, ctx.app.token).json(
                "/v1/sandbox/permissions", {"disk": False}
            ),
        )
        ctx.expect_http(
            "Simulator B cannot operate simulator A",
            401,
            lambda: Loopback(ctx.sim.url, peer.sim.token).json("/v1/status"),
        )
        peer.set_permissions(calendar=True)
        peer.set_clock("2026-02-01T00:00:00Z")
        peer.set_agent_mode(script=["peer only"])
        ctx.check(
            "Each world sees only its virtual permissions, clock and agent script",
            peer.state()["permissions"]["calendar"]
            and not ctx.state()["permissions"]["calendar"]
            and abs(peer.state()["clockOffsetSec"] - ctx.state()["clockOffsetSec"])
            > 30 * 86400
            and ctx.sim_status()["agents"]["script"] == []
            and peer.sim_status()["agents"]["script"] == ["peer only"],
        )
    ctx.check(
        "Closing peer leaves the first process live",
        not peer.world.exists()
        and ctx.app_proc.poll() is None
        and ctx.state()["pending"] is None,
    )
    return ctx.result()
