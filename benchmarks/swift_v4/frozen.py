"""Offline readback only. Immutable inputs, aggregate counts on stdout, no model or network."""

import argparse
import hashlib
import json
import math
import sqlite3
import subprocess
import tempfile
import time
from contextlib import closing
from pathlib import Path

HERE = Path(__file__).resolve().parent
LOCK = json.loads((HERE.parent / "generalization_v106/LOCK.json").read_bytes())["files"]
GROUPS = (
    "bundle",
    "mixed",
    "long",
    "capital",
    "fund",
    "energy",
    "en_en",
    "zh_zh",
    "en_zh",
    "zh_en",
    "tier",
)


def evaluate(folder, binary, env):
    started = time.monotonic()
    for name in ("bank.json", "corpus.db", "docs.json"):
        path = folder / name
        with path.open("rb") as source:
            digest = hashlib.file_digest(source, "sha256").hexdigest()
        if LOCK[folder.name + "/" + name] != digest:
            raise ValueError("Frozen file hash mismatch")
    bank = json.loads((folder / "bank.json").read_bytes())
    sizes = json.loads((folder / "docs.json").read_bytes())["sizes"]
    request = {"documents": len(sizes), "questions": [q["question"] for q in bank]}
    with (
        closing(
            sqlite3.connect(
                (folder / "corpus.db").as_uri() + "?mode=ro&immutable=1", uri=True
            )
        ) as source,
        subprocess.Popen(
            [binary, "--frozen"],
            env=env,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            text=True,
            encoding="utf-8",
        ) as proc,
    ):
        print(json.dumps(request), file=proc.stdin)
        for doc, title, body in source.execute(
            "SELECT id,title,body FROM docs ORDER BY id"
        ):
            print(
                json.dumps(
                    {"id": doc, "title": title, "body": body}, ensure_ascii=False
                ),
                file=proc.stdin,
            )
        proc.stdin.close()
        results = [json.loads(line) for line in proc.stdout]
        if proc.wait() or len(results) != len(bank):
            raise RuntimeError("Incomplete Swift evaluation")
    one = five = covered = all_covered = old = spans = answerable = docs = 0
    latencies = []
    for question, score in zip(bank, results):
        truth = question["evidence"]
        if not truth:
            continue
        answerable += 1
        gold_docs = {doc for doc, _, _ in truth}
        docs += len(gold_docs)
        hits = score["windows"]
        latencies.append(score["milliseconds"])
        one += len(gold_docs & {doc for doc, _, _ in hits[:1]})
        five += len(gold_docs & {doc for doc, _, _ in hits[:5]})
        full = 0
        for doc, lo, hi in truth:
            spans += 1
            old += sizes[doc - 1] <= 1600 or hi <= 800 or lo >= sizes[doc - 1] - 800
            full += any(
                target == doc and start <= lo and end >= hi
                for target, start, end in hits
            )
        covered += full
        all_covered += full == len(truth)
    p95 = sorted(latencies)[math.ceil(len(latencies) * 0.95) - 1]
    print(
        folder.name,
        len(sizes),
        sum(sizes),
        f"{answerable}/{len(bank)}",
        f"{one}/{docs}",
        f"{five}/{docs}",
        f"{covered}/{spans}",
        f"{all_covered}/{answerable}",
        f"{old}/{spans}",
        p95,
        round(time.monotonic() - started, 1),
        flush=True,
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cache", type=Path, help="Authorized frozen gen_v106 directory")
    parser.add_argument(
        "binary", type=Path, help="Test-only Dream2Checks compiled by check-dream2.sh"
    )
    parser.add_argument("--groups", nargs="+", choices=GROUPS, default=GROUPS)
    args = parser.parse_args()
    print(
        "group docs characters with_evidence R@1 R@5 span@5 all@5 legacy_visible p95_ms wall_s",
        flush=True,
    )
    with tempfile.TemporaryDirectory() as tmp:
        env = {
            "HOME": tmp,
            "CFFIXED_USER_HOME": tmp,
            "TMPDIR": tmp + "/",
            "PATH": "/usr/bin:/bin",
            "TZ": "Asia/Shanghai",
        }
        for group in args.groups:
            evaluate(args.cache.resolve() / group, args.binary.resolve(), env)


if __name__ == "__main__":
    main()
