"""Recompute public aggregate statistics, without credentials or access to the corpus."""

import json
import re
from pathlib import Path

HERE = Path(__file__).resolve().parent


def read(name):
    raw = (HERE / (name + ".json")).read_text()
    assert not re.search(
        r"(?i)/Users/|/private/|bearer |ark-[a-z0-9-]{16,}|sk-[a-z0-9_-]{12,}|@\w+[.]",
        raw,
    )
    return json.loads(raw)


def stats(m):
    events = m["events"]
    assert all(
        set(e)
        <= {
            "ms",
            "model",
            "context",
            "role",
            "stage",
            "reason",
            "effort",
            "provider",
            "read_left",
            "limit",
            "input",
            "last_input",
            "window",
            "output",
            "cached",
            "tokens",
            "tool",
            "ok",
            "compactions",
            "request",
            "status",
            "finish",
        }
        for e in events
    )
    contexts = []
    for i in sorted({e["context"] for e in events}):
        rows = [e for e in events if e["context"] == i]
        head = next(e for e in rows if e.get("stage") == "start")
        end = next(e for e in reversed(rows) if e.get("stage") == "end")
        tokens = [e for e in rows if "tokens" in e]
        tools = [e for e in rows if "tool" in e]
        assert len(tools) <= head["limit"]
        after = [
            e
            for e in tools
            if e.get("compactions")
            and "wiki" in e["tool"]
            and e["tool"].startswith(("update", "create", "merge"))
            and e["ok"]
        ]
        contexts.append(
            {
                "role": head["role"],
                "stop": end["reason"],
                "calls": len(tools),
                "errors": sum(not t["ok"] for t in tools),
                "read_chars": head["read_left"] - end["read_left"],
                "tokens": tokens[-1]["tokens"],
                "peak_input": max((e.get("last_input", 0) for e in tokens), default=0)
                or None,
                "compactions": sum(e.get("stage") == "compacted" for e in rows),
                "post_compact_writes": len(after),
            }
        )
    assert m["tokens"] == sum(c["tokens"] for c in contexts)
    return {"ms": m["elapsed_ms"], "gain": m["gain"], "contexts": contexts}


def summary():
    out = {}
    review = read("long-review")
    for n in (1, 2):
        j = read(f"long{n}")
        s = j["published"]
        assert s["covered"] == sum(b - a for d in s["docs"] for a, b in d["spans"])
        assert sum(s["citations"]) == review[n - 1]["verified"]
        out[f"long{n}"] = {
            **stats(j["metrics"]),
            "covered": s["covered"],
            "gain_all": s["covered"] - j["prior"]["covered"],
            "chars": s["chars"],
            "touched": s["touched"],
            "blocks": s["blocks"],
            "pages": s["pages"],
            "verified": review[n - 1]["verified"],
            "landing": review[n - 1]["landing"]["total"],
        }
    for name in ("mixed", "legacy", "ark"):
        j = read(name + "-eval")
        scores = {}
        for cell, v in j["grid"].items():
            reached = {
                k: sum(
                    len(v["queries"][q]["steps"][0]["targets"][k]) == len(goals)
                    for q, goals in j["gold"].items()
                    if goals
                )
                for k in ("raw", "all", "wiki", "note")
            }
            assert all(v["first"][k] == val for k, val in reached.items())
            scores[cell] = v["first"]
        out[name] = {
            **stats(j["metrics"]),
            "covered": j["covered"],
            "pages": len(j["landing"]["pages"]),
            "landing": j["landing"]["total"],
            "scores": scores,
        }
    out["million"] = {
        layout: {
            k: sum(
                (q["8000"]["first_complete"] or {}).get("page") == 1
                for q in rows.values()
            )
            for k, rows in v["queries"].items()
        }
        for layout, v in read("million-eval").items()
    }
    formats = list(read("inventory")["supported"].values())
    out["formats"] = {
        k: sum(r[k] for r in formats) for k in ("input", "ok", "chars", "blocks")
    }
    for version in ("default", "ark"):
        j = read("zip-" + version)
        assert (
            j["selftest"]["ok"] and j["explicit_share"] and j["revoked_handle_rejected"]
        )
        out["zip-" + version] = {
            **stats(j["study"]),
            "entries": j["entries"],
            "verified_ui_chunks": j["verified_ui_chunks"],
        }
    return out


if __name__ == "__main__":
    print(json.dumps(summary(), indent=2))
