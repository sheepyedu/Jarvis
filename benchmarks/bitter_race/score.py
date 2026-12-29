"""Aggregate only numeric, closed-category results. Never export generated text."""

from statistics import mean

from corpus import CACHE, load, sha
from protocol import citations, deterministic, verdict
from run import JUDGES, questions


def summary(track, name):
    root = CACHE / "r00" / track / name
    write = load(root / "write.json")
    spans = load(root / "spans.json")
    memory = load(root / "memory.json")
    result = {"write": write}
    for mode in ("hybrid", "pure"):
        if mode == "pure" and not memory:
            result[mode] = None
            continue
        dest = root / mode
        scores = []
        for i, q in enumerate(questions(name)):
            path = dest / f"{i:02}.json"
            row = load(path)
            packet = (
                load(path.with_suffix(".packets"))
                if mode == "hybrid"
                else [{"items": memory}]
            )
            trace = citations(row["answer"], packet, spans)
            assert row["trace"] == trace
            score = deterministic(row["answer"], q)
            assert score == row["score"]
            public = {
                k: row[k]
                for k in (
                    "seconds",
                    "tokens",
                    "tools",
                    "tool_errors",
                    "rounds",
                    "trace",
                )
            }
            public["score"] = round(score, 6)
            for referee in JUDGES:
                j = dest / referee / path.name
                v = verdict(j.read_text())
                assert v["response_sha"] == sha(path.read_bytes())
                public[referee] = {
                    k: v[k] for k in ("score", "fatal", "tokens", "seconds")
                }
            scores.append(public)
        result[mode] = {
            "n": len(scores),
            "rows": scores,
            "seconds": round(sum(x["seconds"] for x in scores), 3),
            "tokens": sum(x["tokens"] for x in scores),
            "tools": sum(x["tools"] for x in scores),
            "traceable": sum(x["trace"]["grounded"] for x in scores),
            "invalid_ids": sum(
                x["trace"]["total"] - x["trace"]["valid"] for x in scores
            ),
            "score": round(mean(x["score"] for x in scores), 6),
        }
        for referee in JUDGES:
            result[mode][referee] = {
                "score": round(mean(x[referee]["score"] for x in scores), 6),
                "fatal": sum(x[referee]["fatal"] for x in scores),
                "tokens": sum(x[referee]["tokens"] for x in scores),
            }
    return result
