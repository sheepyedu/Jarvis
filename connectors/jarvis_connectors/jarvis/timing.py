"""Per-source delivery rules, shared by launchd and in-app refreshes."""

import json
import time

from ..messages.engine import write_json
from . import LOCAL_PROVIDERS

DEFAULT_MINUTES = 20


def preference(root, source):
    path = root / "jarvis/timing-v1.json"
    if not path.exists():
        return {}
    try:
        if path.is_symlink() or path.stat().st_size > 1048576:
            raise ValueError
        item = json.loads(path.read_bytes()).get(source, {})
        if not isinstance(item, dict) or type(item.get("enabled", True)) is not bool:
            raise ValueError
        minutes = item.get("minutes")
        if "minutes" in item and (
            type(minutes) is not int
            or not (0 <= minutes <= 10080 or (source == "x" and minutes == -1))
        ):
            raise ValueError
        if type(item.get("manualAt", 0)) is not int:
            raise ValueError
        return item
    except (AttributeError, TypeError, OSError, ValueError):
        return {"enabled": False}


def due(root, source, attempts, now):
    item = preference(root, source)
    if source == "orca" and item.get("orcaLink") is not True:
        return False
    minutes = item.get("minutes", DEFAULT_MINUTES)
    if not item.get("enabled", True) or minutes <= 0:
        return False
    last = max(attempts.get(source, 0), item.get("manualAt", 0))
    return now < last - 60 or now - last >= 60 * minutes


def timed(root, members, execute, clock=time.time):
    folder = root / "jarvis"
    receipt = folder / "background.json"
    path = folder / "attempts-v1.json"
    previous = (
        json.loads(receipt.read_bytes()).get("sources", {}) if receipt.exists() else {}
    )
    attempts = json.loads(path.read_bytes()) if path.exists() else {}
    results = {}
    expanded = []
    for name in members:
        expanded.extend(LOCAL_PROVIDERS if name == "local_agents" else [name])
    for source in dict.fromkeys(expanded):
        now = int(clock())
        if not due(root, source, attempts, now):
            continue
        # Check the live rule immediately before each launch. A long job may span a settings change.
        attempts[source] = now
        write_json(path, attempts)
        item = execute(source)
        item["at"] = int(clock())
        results[source] = item
        previous[source] = item
        if source in LOCAL_PROVIDERS:
            previous.pop("local_agents", None)
        write_json(
            receipt,
            {
                "ok": all(x["ok"] for x in previous.values()),
                "time": int(clock()),
                "sources": previous,
            },
        )
    return {
        "ok": all(x["ok"] for x in results.values()),
        "time": int(clock()),
        "sources": results,
    }
