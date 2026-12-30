"""Offline public evidence checks. Python 3.11+, no login or original files required."""

import json
import re
from collections import Counter
from pathlib import Path

HERE = Path(__file__).resolve().parent


def load(stem):
    text = (HERE / (stem + ".json")).read_text()
    assert not re.search(
        r"(?i)/Users/|/private/|/tmp/|bearer |ark-[a-z0-9-]{16,}|sk-[a-z0-9_-]{12,}|@\w+[.]|[a-z0-9-]{5,}[.]sqlite",
        text,
    )
    return json.loads(text)


def metrics(name):
    data = load(name)
    m = data["metrics"]
    events = m["events"]
    assert all(
        set(e)
        <= {
            "ms",
            "context",
            "tool",
            "ranges",
            "ok",
            "read_left",
            "version",
            "page",
            "compactions",
            "role",
            "reason",
            "stage",
            "limit",
            "effort",
            "provider",
            "model",
            "input",
            "last_input",
            "output",
            "cached",
            "tokens",
            "window",
        }
        for e in events
    )
    assert (
        events[0]["model"] == "gpt-6.3-astra"
        and events[0]["effort"] == "high"
        and events[0]["provider"] == "openai"
    )
    assert m["read_budget"] == 260000 and {e["context"] for e in events} == {1}
    usage = [e for e in events if "tokens" in e]
    tools = [e for e in events if "tool" in e]
    assert m["tokens"] == usage[-1]["tokens"] and events[-1]["stage"] == "end"
    assert len(tools) <= m["lead_calls"]
    result = {
        "ms": m["elapsed_ms"],
        "tokens": m["tokens"],
        "peak": max(e["last_input"] for e in usage),
        "cached": usage[-1]["cached"],
        "calls": len(tools),
        "errors": sum(not t["ok"] for t in tools),
        "stop": events[-1]["reason"],
        "compactions": sum(e.get("stage") == "compacted" for e in events),
        "read": m["read_budget"] - events[-1]["read_left"],
        "target_gain": m["gain"],
    }
    if "documents" in data:
        docs = data["documents"]
        assert all(0 <= a < b <= d["chars"] for d in docs for a, b in d["spans"])
        assert all(sum(b - a for a, b in d["spans"]) == d["covered"] for d in docs)
        result.update(
            pages=data["pages"],
            **{
                k: sum(d[k] for d in docs)
                for k in ("chars", "covered", "touched", "chunks")
            },
        )
    home = data["home"]
    assert all(
        re.fullmatch(r"[0-9a-f]{16}", e["path_id"])
        and set(e) == {"path_id", "group", "before", "after"}
        for e in home["changed"]
    )
    result["home"] = Counter(
        x["group"]
        + ("_new" if not x["before"] else "_deleted" if not x["after"] else "_modified")
        for x in home["changed"]
    )
    return result


def curve(name):
    d = load(name + "-read")
    assert d["caps"] == [[4, 12000], [8, 12000], [12, 16000]]
    out = {}
    for mode, g in d["grid"].items():
        success = []
        q = g["queries"]
        for n, cap in d["caps"]:
            rows = [row[str(n)] for row in q.values()]
            assert all(
                r["reads"] <= n
                and r["rpc"] == r["reads"] + 1
                and (not r["ok"] or r["chars"] <= cap)
                for r in rows
            )
            assert sum(r["ok"] for r in rows) == g["by_cap"][str(n)]
            success.append(sum(r["ok"] for r in rows))
        out[mode] = {
            "scores": success,
            "over": sum(
                row[str(n)]["over"] for n, _ in d["caps"] for row in q.values()
            ),
        }
        if "global" in q:
            out[mode]["global4"] = q["global"]["4"]
            out[mode]["raw4"] = g["overview_raw4"]["4"]
        else:
            out[mode]["hit12"] = [k for k, v in q.items() if v["12"]["ok"]]
    return out


def report():
    names = ["standard", "conflicts", "old-mixed", "old-legacy", "old-ark"]
    trials = ["long1", "long2", "long3", "standard1", "conflicts1", "zip"]
    jobs = {name: metrics(name) for name in trials}
    assert all(jobs[t]["chars"] == 560354 for t in trials[:3])
    assert (
        load("zip")["closed_during_study"]
        and load("zip")["private_head"] == 1
        and load("zip")["old_reader_denied"]
    )
    assert (
        load("isolation")["control"]["mcp_started"]
        and not load("isolation")["protected"]["mcp_started"]
    )
    curves = {n: curve(n) for n in names + trials[:3] + ["old-long1", "old-long2"]}
    totals = {
        n: [d["counts"]["all"] for d in load(n + "-anchors")]
        for n in names + ["long", "old-long"]
    }
    return {
        "runs": jobs,
        "curves": curves,
        "numbers": totals,
        "performance": load("local")["timings"],
    }


if __name__ == "__main__":
    print(json.dumps(report(), indent=2))
