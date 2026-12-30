"""Offline parity against v1.06. Never load a provider or print source text.

Run in connectors/.venv on synthetic data by default. Use --cache for a read-only gen_v106 cache.
The scripted planner/writer sees only native writer prompts, never questions.
Retrieval uses exact evidence substrings as probes, NOT an answer benchmark.
"""

import argparse
import asyncio
import hashlib
import importlib
import json
import random
import re
import sqlite3
import subprocess
import sys
import tempfile
from collections import Counter
from contextlib import closing
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / "memorax-dreaming/src"), str(ROOT / "connectors")]
import dreamlite
from jarvis_connectors.dreamhost.ledger import SCHEMA, Library, merge
from jarvis_connectors.dreamhost.lite import CALLS, LIMIT, FlowBridge, priorities

LOCK = json.loads((ROOT / "benchmarks/generalization_v106/LOCK.json").read_bytes())


def baseline(folder):
    # Read a pinned tree without relying on any installed historical backend.
    rev = LOCK["revision"]
    assert rev == "140f530d1e25e42a0f61844a365f503ebe0cd60a"
    package = folder / "prior"
    package.mkdir()
    for module in ("__init__", "catalog", "store", "writer", "engine"):
        path = "memorax-dreaming/src/dreamlite/" + module + ".py"
        (package / (module + ".py")).write_bytes(
            subprocess.check_output(["git", "show", f"{rev}:{path}"], cwd=ROOT)
        )
    sys.path.insert(0, str(folder))
    return importlib.import_module("prior")


def covered(spans, target):
    n, a, b = target
    for k, start, end in sorted(spans):
        if k == n and start <= a < end:
            a = end
    return a >= b


async def scripted(role, prompt):
    data = json.loads(prompt.rsplit("\n", 1)[1])
    if role == "plan":
        # Stable interleaving exercises sharding, refinement and per-source caps.
        rows = [int(row.split("|", 1)[0]) for row in data["list"].splitlines()]
        return json.dumps((rows[::2] + rows[1::2])[: data["limit"]])
    if role == "reconcile":
        return "[]"
    return json.dumps(
        {
            "notes": [
                {"title": "passage", "text": "record", "sources": [x["id"]]}
                for x in data["passages"]
            ]
        }
    )


async def run(kernel, folder, case):
    book = kernel.Track(
        FlowBridge(scripted, lambda: None), "fixture", (), ("test", "test")
    )
    docs = folder / "corpus.db"
    with (
        closing(
            sqlite3.connect(docs.as_uri() + "?mode=ro&immutable=1", uri=True)
        ) as src,
        closing(book.connect(None, book.scope, True)) as db,
    ):
        stats = await book.write(
            db,
            src.execute("SELECT * FROM docs ORDER BY id"),
            {"calls": CALLS, "reads": LIMIT, "pure": 24000},
        )
        db.db.executescript(SCHEMA)
        db.db.execute("""INSERT INTO membership(id,origin,revision,anchors,gaps)
                         SELECT id,id,id,'[[0,"text"]]','[]' FROM docs""")
        db.db.commit()
        # No question files or target offsets have been read up to this point.
        bank = json.loads((folder / "bank.json").read_bytes())
        first_sends = stats["sends"]
        citations = [span for note in db.context().values() for span in note["spans"]]
        counts = Counter(
            files=src.execute("SELECT count(*) FROM docs").fetchone()[0],
            chars=src.execute("SELECT sum(length(body)) FROM docs").fetchone()[0],
            calls=len(stats["sends"]),
            charged=stats["charged"],
            questions=len(bank),
        )
        assert counts["calls"] <= CALLS and counts["charged"] <= LIMIT
        assert stats["nonempty"] and not stats["invalid_ids"]
        hits = []
        for task in bank:
            for n, a, b in task["evidence"]:
                counts["spans"] += 1
                counts["cited"] += covered(citations, (n, a, b))
                text, size = src.execute(
                    "SELECT substr(body,?,?),length(body) FROM docs WHERE id=?",
                    (a + 1, min(b - a, 72), n),
                ).fetchone()
                counts["edge"] += b <= 800 or a >= size - 800
                term = text.strip()
                if len(term) < 2:
                    term = (
                        src.execute(
                            "SELECT substr(body,?,32) FROM docs WHERE id=?", (a + 1, n)
                        )
                        .fetchone()[0]
                        .strip()
                    )
                assert 2 <= len(term) <= 512
                if kernel is dreamlite:
                    # Use the production inspect endpoint, including its window limits.
                    items = Library(folder).inspect(
                        db, {"term": term, "epoch": db.snapshot()[2]}
                    )["items"]
                    spans = [(r["source"], r["start"], r["end"]) for r in items]
                else:
                    reader = kernel.engine.Reader(db.view(), [])
                    items = reader.call("pull", {"terms": [term]})["items"]
                    spans = [tuple(x["spans"][0]) for x in items]
                hits.append(spans)
                counts["documents"] += any(i == n for i, _, _ in spans)
                counts["windows"] += covered(spans, (n, a, b))
            if "missing" in task:
                assert not kernel.engine.search(db, [task["missing"]])
                counts["absent"] += 1
                continue
            # Batch IDs come only from question text. This group is a realistic
            # exact-key check independent of the gold-substring diagnostic.
            if case in {"en_en", "en_zh", "zh_en", "zh_zh", "synthetic"}:
                batch = re.search(r"RX\d{6}", task["question"])
                assert batch
                results = kernel.engine.search(db, [batch.group()])
                counts["key"] += 1
                counts["found"] += all(
                    any(
                        i == n and pos - 530 <= a and pos + 890 >= b
                        for i, pos in results
                    )
                    for n, a, b in task["evidence"]
                )
        waves = []
        if case in ("long", "mixed"):
            for wave in range(3):
                if wave:
                    ids = {r[0] for r in db.db.execute("SELECT id FROM docs")}
                    revisit, priority = (
                        priorities(db) if kernel is dreamlite else (ids, [])
                    )
                    stats = await book.write(
                        db,
                        (),
                        {
                            "calls": CALLS,
                            "reads": LIMIT,
                            "pure": 24000,
                            "revisit": revisit or ids,
                            "priority": priority,
                        },
                    )
                assert len(stats["sends"]) <= CALLS and stats["charged"] <= LIMIT
                total = 0
                with db.transaction() as conn:
                    for n, spans in list(
                        conn.execute("SELECT id,coverage FROM membership")
                    ):
                        joined = merge(
                            json.loads(spans)
                            + [[a, b] for k, a, b in stats["intervals"] if k == n]
                        )
                        conn.execute(
                            "UPDATE membership SET coverage=? WHERE id=?",
                            (json.dumps(joined), n),
                        )
                        total += sum(b - a for a, b in joined)
                waves.append(total)
        return (
            counts,
            tuple((role, length, sha) for role, length, sha in first_sends),
            citations,
            hits,
        ), waves


def synthetic(folder, seed):
    """Same filenames and templates, independent amounts and positions."""
    rng = random.Random(seed)
    folder.mkdir()
    bank = []
    with closing(sqlite3.connect(folder / "corpus.db")) as db:
        db.execute("CREATE TABLE docs(id INTEGER PRIMARY KEY,title,body)")
        for n, code in enumerate(rng.sample(range(100000, 1000000), 129), 1):
            size = (1600, 1601, 12001, 64000, 64001, 250000)[n % 6]
            if n == 1:
                size = 1000001
            tag = f"RX{code}"
            old, new = rng.sample(range(1000, 9900), 2)
            days = rng.randrange(10, 80)
            if n % 3 == 0:
                fact = f"批号\t失效收款 EUR\t终版退款 EUR\t签字后天数\r\n{tag}\t{old}\t{new}\t{days}"
            elif n % 3 == 1:
                fact = f"{tag} · draft fee {old} void. Refund EUR {new} within {days} days."
            else:
                fact = f"{tag} 旧稿收取 {old} 欧元已作废，终版退还 {new} 欧元，签字后 {days} 天到账。"
            start = size - len(fact) if n == 1 else rng.randrange(size // 4, size // 2)
            filler = "复核🧾e\u0301" if n % 2 else "report. "
            text = (filler * (size // len(filler) + 1))[:size]
            text = text[:start] + fact + text[start + len(fact) :]
            db.execute("INSERT INTO docs VALUES(?,?,?)", (n, "template.txt", text))
            bank.append(
                {
                    "question": f"核对 {tag} 终版",
                    "evidence": [[n, start, start + len(fact)]],
                }
            )
        db.commit()
    bank.append({"question": "无依据", "missing": "RX000000", "evidence": []})
    (folder / "bank.json").write_text(json.dumps(bank))


async def main(root, seed):
    total = Counter()
    with tempfile.TemporaryDirectory() as tmp:
        if root is None:
            root = Path(tmp)
            synthetic(root / "synthetic", seed)
            print("Synthetic seed", seed)
            names = ["synthetic"]
        else:
            names = sorted({f.split("/")[0] for f in LOCK["files"]})
            for f, sha in LOCK["files"].items():
                with (root / f).open("rb") as handle:
                    assert hashlib.file_digest(handle, "sha256").hexdigest() == sha
            print("Verified", len(LOCK["files"]), "frozen input hashes", flush=True)
        prior = baseline(Path(tmp))
        for case in names:
            old, before = await run(prior, root / case, case)
            new, after = await run(dreamlite, root / case, case)
            assert old == new, f"Regression in {case}"
            if before:
                print("Cumulative coverage", case, before, after, flush=True)
                assert before[0] == after[0] and all(
                    x <= y for x, y in zip(before, after)
                )
            print(case, json.dumps(dict(new[0]), sort_keys=True), flush=True)
            total.update(new[0])
    assert total["key"] == total["found"] == (129 if names == ["synthetic"] else 48)
    print("Parity", dict(total))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", type=Path)
    parser.add_argument("--seed", type=int, default=10776)
    args = parser.parse_args()
    asyncio.run(main(args.cache.resolve() if args.cache else None, args.seed))
