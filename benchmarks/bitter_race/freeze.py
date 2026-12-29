"""Tier 1 v2. Requires the original private, read-only exports and exact v1 lock."""

import json
import os
import sqlite3
import sys
from contextlib import closing
from functools import lru_cache
from hashlib import sha256
from pathlib import Path

from judge_wire import pack, require

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
CACHE = ROOT / ".race_ref/bench_cache"
LOCK = HERE / "BENCHMARK_LOCK.json"
V1 = HERE / "BENCHMARK_LOCK.v1.json"
OLD = "e01ac9fbff23e3046fe2ab1198a089a5a99917d71143040b83dfd675041b85c1"
SCRIPTS = (
    "adapter.py",
    "freeze.py",
    "judge_wire.py",
    "protocol.py",
    "score.py",
    "run.py",
    "lifecycle.py",
    "size.py",
)
os.umask(0o077)


def digest(x):
    if isinstance(x, Path):
        import hashlib

        with x.open("rb") as f:
            return hashlib.file_digest(f, "sha256").hexdigest()
    return sha256(pack(x).encode()).hexdigest()


def load(path):
    return json.loads(path.read_bytes())


def save(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("x") as f:
        f.write(pack(data) + "\n")


require(digest(V1) == OLD)
ORIGINAL = load(V1)
SIZES = ORIGINAL["sizes"]


def template(name):
    require(name in SIZES)
    (path,) = (CACHE / "templates" / name).glob("*.sqlite3")
    return path


def signature():
    from protocol import JUDGE

    return {
        "version": 2,
        "algorithm": "sha256",
        "previous": OLD,
        "judge": digest(JUDGE),
        "scripts": {s: digest(HERE / s) for s in SCRIPTS},
        "private": {s: digest(CACHE / (s + ".json")) for s in ORIGINAL["private"]},
        "identities": {s: digest(template(s).parent / "ids.json") for s in SIZES},
        "templates": ORIGINAL["templates"],
        "sizes": SIZES,
        "r0_ledger": digest(HERE / "runs/round_00.json"),
    }


def verify(name=None):
    sig = signature()
    require(
        load(LOCK) == sig
        and all(sig[k] == ORIGINAL[k] for k in ("private", "identities"))
    )
    if name:
        require(digest(template(name)) == sig["templates"][name])
    return digest(LOCK)


def questions(name):
    return load(CACHE / ("special.json" if name == "S5_S6" else "pool.json"))


class Exam:
    def __init__(self, name):
        self.name = name
        self.paths = load(CACHE / (name + ".json"))
        self.ids = load(template(name).parent / "ids.json")
        self.numbers = {p: n for n, p in enumerate(self.paths, 1)}
        self.db = sqlite3.connect(
            template(name).as_uri() + "?mode=ro&immutable=1", uri=True
        )
        self.bank = questions(name)
        self.needles = load(CACHE / "needles.json")
        require(
            len(self.numbers) == SIZES[name] and self.ids.keys() == self.numbers.keys()
        )
        self.text = lru_cache(64)(self._text)

    def _text(self, n):
        require(type(n) is int and 1 <= n <= len(self.paths))
        return json.loads(
            self.db.execute(
                "SELECT material FROM sources WHERE id=?",
                (self.ids[self.paths[n - 1]],),
            ).fetchone()[0]
        )["text"]

    def documents(self):
        for n, p in enumerate(self.paths, 1):
            yield n, Path(p).name, self._text(n)

    def validate(self, span):
        n, a, b = span
        t = self.text(n)
        require(type(a) is type(b) is int and 0 <= a < b <= len(t))
        return t[a:b]

    def gold(self, item):
        path, a, b, q = item
        coords = (self.numbers[path], a, b)
        require(self.validate(coords) == q)
        return coords

    def close(self):
        self.text.cache_clear()
        self.db.close()


if __name__ == "__main__":
    for name in SIZES:
        require(digest(template(name)) == ORIGINAL["templates"][name])
        with closing(Exam(name)) as exam:
            for question in exam.bank:
                for item in question["evidence"]:
                    exam.gold(item)
            for needle in exam.needles:
                exam.gold(needle["evidence"])
    if sys.argv[1:] == ["seal"]:
        require(digest(LOCK) == OLD)
        sig = signature()
        require(all(sig[k] == ORIGINAL[k] for k in ("private", "identities")))
        tmp = LOCK.with_suffix(".new")
        save(tmp, sig)
        tmp.replace(LOCK)
    print(verify())
