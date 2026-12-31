"""Offline probes. R6 original scorer runs on a disposable clone of each publication."""

import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import time
from contextlib import closing
from pathlib import Path

from dreamlite.catalog import catalogue
from dreamlite.store import Store
from exam import HERE, HOME, SETS, load, save
from publish import docs
from rules import BUDGET, folder, grid, name, waves
from seal import verify

R6 = HERE.parent / "dreaming_eval/r6"


def shift_flags(s):
    tasks = load(HOME / s / "bank.json")
    info = load(HOME / s / "docs.json")
    with closing(Store(None, ("blind", s), True)) as store:
        ids = store.import_all(docs(s))
        rows, lookup, _, heads = catalogue(store, ids, int(0.49 * BUDGET["reads"]))
        flags = []
        for task in tasks:
            ((n, a, b),) = task["evidence"]
            body = store.db.execute(
                "SELECT body FROM docs WHERE id=?", (n,)
            ).fetchone()[0]
            excerpt = body[a:b]
            centers = [p for i, (k, p) in lookup.items() if i > heads and k == n]
            overlap = [p for p in centers if p - 80 < b and p + 82 > a]
            proposed = [
                i
                for i, (k, p) in lookup.items()
                if k == n and i > heads and p - 80 < b and p + 82 > a
            ]
            if task["kind"] in ("standalone", "native"):
                key = None
            else:
                start = excerpt.index("RX")
                key = excerpt[start : start + 8]
            flags.append(
                dict(
                    center=any(a <= p < b for p in centers),
                    overlap=bool(overlap),
                    key_in_peak=any(key in rows[i - 1][2] for i in proposed)
                    if key
                    else None,
                    key_in_head=any(key in row[2] for row in rows[:heads])
                    if key
                    else None,
                    rank=min(proposed) - heads if proposed else None,
                    depth=round(a / info["sizes"][n - 1], 4),
                )
            )
    return dict(flags=flags, peaks=len(rows) - heads, heads=heads)


def legacy(job, w):
    target = folder(job)
    old = (
        "long" + str(w)
        if job[0] == "long"
        else "conflicts"
        if job[3] == "conflict"
        else "standard"
    )
    previous = load(R6 / (old + "-read.json"))
    key = load(target / f"wave{w}.json")["key"]
    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        (root / ("project" if job[0] == "long" else "key")).write_text(key)
        fn = key + ".sqlite3"
        with (
            closing(sqlite3.connect(target / str(w) / fn)) as src,
            closing(sqlite3.connect(root / fn)) as dst,
        ):
            src.backup(dst)
        env = {
            k: v
            for k, v in os.environ.items()
            if k not in ("ARK_API_KEY", "ARK_BASE_URL", "ARK_MODEL")
        }
        res = subprocess.run(
            [sys.executable, R6 / "routes.py", root, str(w)],
            capture_output=True,
            env=env,
            timeout=480,
            check=False,
        )
        if res.returncode:
            (target / f"r6-{w}.log").write_bytes(res.stderr)
            raise RuntimeError("R6 replay failed")
        now = json.loads(res.stdout)
        assert now["gold"] == previous["gold"] and now["caps"] == previous["caps"]

        def numeric(x):
            return {
                k: {
                    "caps": r["by_cap"],
                    "ok": {
                        i: [int(t[str(n)]["ok"]) for n, c in previous["caps"]]
                        for i, t in r["queries"].items()
                    },
                }
                for k, r in x["grid"].items()
            }

        return {"v105": numeric(previous), "v106": numeric(now)}


if __name__ == "__main__":
    print(verify(), flush=True)
    for s in SETS[5:10]:
        dest = HOME / s / "shifts.json"
        if not dest.exists():
            save(dest, shift_flags(s))
        print(
            s,
            {
                k: sum(1 for v in load(dest)["flags"] if v[k])
                for k in ("center", "overlap", "key_in_peak", "key_in_head")
            },
            flush=True,
        )
    for job in grid():
        if job[0] not in ("mixed", "long"):
            continue
        for n in waves(job):
            dest = folder(job) / f"r6-{n}.json"
            while (
                not (folder(job) / f"wave{n}.json").exists()
                and not (folder(job) / "end.json").exists()
            ):
                time.sleep(4)
            if not (folder(job) / f"wave{n}.json").exists():
                continue
            if not dest.exists():
                save(dest, legacy(job, n))
            print(name(job), n, load(dest)["v106"]["combined"]["caps"], flush=True)
