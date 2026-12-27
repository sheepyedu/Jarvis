"""Virtual permissions, navigation, settings and HUD on a fresh desktop."""

from e2e.ax_driver import BUNDLE, PERMISSIONS

SCENARIO_ID = "01"
SCENARIO_NAME = "Onboarding and virtual permissions"
WORLD_PRESET = "fresh"


def run(ctx) -> dict:
    ctx.check("Sandbox bundle ID", ctx.health["bundleId"] == BUNDLE)
    initial = ctx.state()
    expected = ctx.meta["default_permissions"]
    ctx.check(
        "Initial virtual permissions match fresh world",
        set(PERMISSIONS) <= expected.keys() and initial["permissions"] == expected,
        initial["permissions"],
    )
    ctx.navigate("jarvis", "chat")
    ctx.screenshot("01-welcome")
    titles = ctx.ax_windows()
    if titles is None:
        ctx.skip("Optional AX window check", "AX unavailable or not already authorized")
    else:
        ctx.metrics["ax_window_count"] = len(titles)
        ctx.check(
            "AX found a titled Jarvis window for the launched PID",
            len(titles) > 0 and any(title.strip() for title in titles),
        )

    ctx.set_permissions(disk=False, calendar=False)
    ctx.check(
        "Disk and Calendar denial preserves other virtual permissions",
        ctx.state()["permissions"] == dict(expected, disk=False, calendar=False),
    )
    ctx.screenshot("02-restricted")
    granted = dict.fromkeys(PERMISSIONS, True)
    ctx.set_permissions(**granted)
    ctx.check(
        "All virtual permissions recover in the same process",
        ctx.state()["permissions"] == granted and ctx.app_proc.poll() is None,
    )

    destinations = [("jarvis", mode) for mode in ("chat", "todos", "review", "dream")]
    destinations.extend((section, None) for section in ("work", "connectors", "memory"))
    for i, (section, mode) in enumerate(destinations, start=3):
        ctx.navigate(section, mode)
        state = ctx.state()
        ctx.check(
            f"Navigate to {section} / {mode or 'overview'}",
            state["section"] == section and (mode is None or state["mode"] == mode),
            (state["section"], state["mode"]),
        )
        ctx.screenshot(f"{i:02}-{mode or section}")

    for visible in (True, False):
        ctx.navigate(showSettings=visible)
        ctx.check(
            "Settings opens" if visible else "Settings closes", ctx.state()["showSettings"] is visible
        )
        ctx.screenshot("10-settings" if visible else "11-settings-closed")
    for visible in (True, False):
        ctx.navigate("jarvis", "chat", hudVisible=visible)
        ctx.check(
            "Show sandbox HUD" if visible else "Hide sandbox HUD", ctx.state()["hudVisible"] is visible
        )
        if visible:
            ctx.screenshot("12-hud")
    state = ctx.state()
    if "tccPromptCount" in state:
        ctx.check("No native permission requests", state["tccPromptCount"] == 0)
    else:
        ctx.check(
            "Permission changes used the headless virtual permission service",
            ctx.env["JARVIS_SANDBOX_HEADLESS"] == "1" and state["permissions"] == granted,
        )
        ctx.metrics["native_tcc_prompt_count"] = "not exposed by app control"
    ctx.metrics["destinations"] = len(destinations)
    return ctx.result()
