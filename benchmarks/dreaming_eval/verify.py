"""Recompute the public aggregates without a model, credentials or private source files."""

import json
import re
from pathlib import Path

HERE = Path(__file__).resolve().parent


def load(name):
    raw = (HERE / (name + ".json")).read_text()
    if re.search(
        r"(?i)ark-[a-f\d-]{16,}|bearer |/Users/|/private/|(?:sk|ghp)[-_]\w{12,}|@\w+\.",
        raw,
    ):
        raise ValueError("Possible sensitive trace")
    return json.loads(raw)


def metrics(name, run):
    events = run["events"]
    assert all(
        set(event)
        <= {
            "ms",
            "input",
            "output",
            "tokens",
            "cached",
            "status",
            "finish",
            "provider",
            "model",
            "tool",
            "ok",
            "read_left",
            "request",
            "effort",
            "context",
            "stage",
            "role",
            "reason",
            "limit",
            "last_input",
            "window",
            "compactions",
        }
        for event in events
    )
    calls = [x for x in events if "tool" in x]
    usage = [x for x in events if "tokens" in x]
    assert calls
    total = 0
    for i in sorted({e.get("context", 1) for e in events}):
        rows = [e for e in events if e.get("context", 1) == i]
        limit = next(
            (e["limit"] for e in rows if e.get("stage") == "start"),
            run.get("lead_calls", 48),
        )
        assert sum("tool" in e for e in rows) <= limit
        last = next(e["tokens"] for e in reversed(rows) if "tokens" in e)
        assert last > 0
        total += last
    assert usage and total == run.get("tokens", total)
    assert all(v.get("status", 200) == 200 for v in events)
    assert all(v.get("model", run["model"]) == run["model"] for v in events)
    return {
        "run": name,
        "model": run["model"],
        "ms": run["elapsed_ms"],
        "target_gain": run["gain"],
        "calls": len(calls),
        "tool_errors": sum(not x["ok"] for x in calls),
        "updates": sum(x["tool"] == "update_wiki" for x in calls),
        "reported_tokens": total,
    }


def summary():
    rows = []
    samples = load("codex")["samples"]
    for provider in ["codex", "ark"]:
        j = load(provider)
        assert samples == j["samples"] and j["rollback"]["head"] == 1
        assert j["rollback"]["restored"]["wiki"] == j["runs"]["initial"]["wiki"]
        for case in ("initial", "incremental", "fresh"):
            run = j["runs"][case]
            probes = list(run["probes"].values())
            for p in probes:
                for i, a, b in p["gold"]:
                    assert 0 <= a < b <= samples[i]["end"] - samples[i]["start"]
                assert p["hit"] == all(i in p["expanded"] for i, _, _ in p["gold"])
            rows.append(
                {
                    **metrics(case, run),
                    "pages": run["pages"],
                    "notes": run["notes"],
                    "covered": run["covered"],
                    "chars": run["chars"],
                    "hits": sum(p["hit"] for p in probes),
                    "questions": len(probes),
                    "same_page": sum(p["same_page"] for p in probes),
                }
            )
    for suffix in ("default", "codex", "ark", "ark20"):
        name = "bundle-" + suffix
        j = load(name)
        assert (samples if suffix == "default" else samples[2:]) == j["samples"] and j[
            "selftest"
        ]["ok"]
        if suffix == "default":
            assert j["revoked_cursor_rejected"]
            assert j["study"]["model"] == "gpt-6.3-astra"
            assert j["study"]["events"][0]["effort"] == "high"
            grid = j["grid"]
        assert j["revoked_handle_rejected"] and not j["rollback_head"]
        rows.append(
            {
                **metrics(name, j["study"]),
                "entries": j["entries"],
                "verified_ui_chunks": j["verified_ui_chunks"],
                "both_budgets": all(p["both"] for p in j["budgets"].values()),
            }
        )
    offline = load("offline")
    probes = [row for ext in offline["formats"].values() for row in ext["probes"]]
    return {
        "runs": rows,
        "format_probes": len(probes),
        "complete": sum(bool(p.get("complete")) for p in probes),
        "default_hits": {
            b: {
                "first": sum(pages[0]["hit"] for pages in v.values()),
                "paged": sum(pages[-1]["hit"] for pages in v.values()),
            }
            for b, v in grid.items()
        },
        "raw_hits": {
            b: sum(q["hit"] for q in v.values()) for b, v in offline["raw_only"].items()
        },
    }


if __name__ == "__main__":
    print(json.dumps(summary(), indent=2))
