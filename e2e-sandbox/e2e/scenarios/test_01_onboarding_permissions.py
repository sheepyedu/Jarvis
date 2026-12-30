"""Virtual permissions, navigation, settings and HUD on a fresh desktop."""

import json
from contextlib import contextmanager

from e2e.ax_driver import BUNDLE, PERMISSIONS

SCENARIO_ID = "01"
SCENARIO_NAME = "Onboarding and virtual permissions"
WORLD_PRESET = "fresh"


@contextmanager
def prepare_world(ctx):
    # Consent must still be outstanding when SwiftUI first presents the sheet.
    # Keep fresh's default behavior unchanged for manual users and other tests.
    ctx.env["JARVIS_SANDBOX_PERMS_JSON"] = json.dumps(
        dict(ctx.meta["default_permissions"], notifications=False)
    )
    yield


def run(ctx) -> dict:
    ctx.check("Sandbox bundle ID", ctx.health["bundleId"] == BUNDLE)
    ctx.eventually(
        "First launch presents the permissions sheet",
        lambda: ctx.state()["firstPanel"] == "permissions" and ctx.state()["hasSheet"],
    )
    initial = ctx.state()
    expected = dict(ctx.meta["default_permissions"], notifications=False)
    ctx.check(
        "Initial virtual permissions match fresh world",
        set(PERMISSIONS) <= expected.keys() and initial["permissions"] == expected,
        initial["permissions"],
    )
    ctx.check(
        "Fresh install has no prior chat or memory",
        initial["chatCount"] == initial["memoryCount"] == 0,
    )
    ctx.screenshot("01-welcome", surface="sheet")
    titles = ctx.ax_windows()
    locked = initial.get("lockedWindow")
    if not titles and locked:
        ctx.check(
            "Locked session has a registered, titled AppKit AX window for this PID",
            locked["pid"] == ctx.app_proc.pid
            and locked["registered"]
            and locked["role"] == "AXWindow"
            and bool(locked["title"].strip()),
            locked,
        )
        ctx.metrics["window_probe"] = "locked-session AppKit accessibility"
    elif titles is None:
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
    ctx.screenshot("02-restricted", surface="sheet", different_from="01-welcome")
    granted = dict.fromkeys(PERMISSIONS, True)
    ctx.set_permissions(**granted)
    ctx.check(
        "All virtual permissions recover in the same process",
        ctx.state()["permissions"] == granted and ctx.app_proc.poll() is None,
    )

    def routed():
        state = ctx.state()
        return (
            state["firstPanel"] is None
            and not state["hasSheet"]
            and state["section"] == "connectors"
        )

    ctx.eventually(
        "Granting the final permission automatically routes to Connectors", routed
    )
    ctx.screenshot("02-authorized", surface="main")

    destinations = [("jarvis", mode) for mode in ("chat", "todos", "review", "dream")]
    destinations.extend((section, None) for section in ("connectors", "memory"))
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
            "Settings opens" if visible else "Settings closes",
            ctx.state()["showSettings"] is visible,
        )
        ctx.eventually(
            "Settings sheet visibility matches navigation",
            lambda visible=visible: ctx.state()["hasSheet"] is visible,
        )
        if visible:
            ctx.screenshot("09-settings", surface="sheet", different_from="08-memory")
        else:
            ctx.screenshot(
                "10-settings-closed", surface="main", different_from="09-settings"
            )
    for visible in (True, False):
        ctx.navigate("jarvis", "chat", hudVisible=visible)
        ctx.check(
            "Show sandbox HUD" if visible else "Hide sandbox HUD",
            ctx.state()["hudVisible"] is visible,
        )
        if visible:
            ctx.screenshot("11-hud", surface="main", different_from="03-chat")
    state = ctx.state()
    if "tccPromptCount" in state:
        ctx.check("No native permission requests", state["tccPromptCount"] == 0)
    else:
        ctx.check(
            "Permission changes used the headless virtual permission service",
            ctx.env["JARVIS_SANDBOX_HEADLESS"] == "1"
            and state["permissions"] == granted,
        )
        ctx.metrics["native_tcc_prompt_count"] = "not exposed by app control"
    ctx.metrics["destinations"] = len(destinations)
    return ctx.result()
