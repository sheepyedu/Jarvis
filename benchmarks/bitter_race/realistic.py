"""Additional private exams. Only commitments are published, never coordinates or titles."""

import argparse
import random
import re
import sqlite3
from contextlib import closing
from functools import lru_cache
from pathlib import Path
from statistics import mean

from freeze import CACHE, HERE, Exam, digest, load, save, verify
from judge_wire import require
from tier2 import LOCK as ORIGINAL

SEEDS = (7331, 9421, 12043)
LOCK = HERE / "TIER2B_REALISTIC_LOCK.json"
STORE = CACHE / "realistic"
# Rewrite one predicate in a pre-existing, self-contained English headline.
PREDICATE = re.compile(
    r"(?m)^# ([^\n]{15,160}?)\b(Raises|Lowers|Increases|Decreases|Cuts) "
    r"((?:PT|Price Target) (?:to|To) \$(\d+(?:\.\d+)?))[ \t]*$"
)


def build(seed, base, special):
    rng = random.Random(seed)
    info = load(CACHE / "selection.json")
    core = info["core"]
    pr = sum(info["pr"], [])
    extra = [p for p in special.paths if p in info["visual"]]
    exclude = set(core + pr + info["visual"])
    inventory = [r for r in load(CACHE / "inventory.json") if r["path"] not in exclude]
    long = [r["path"] for r in inventory if 500000 <= r["chars"] <= 800000]
    short = [r["path"] for r in inventory if 0 < r["chars"] <= 2500]
    pins = load(CACHE / "needles.json")
    targets = sorted({x["evidence"][0] for x in pins})
    free = rng.sample(targets, 4) + rng.sample(sorted(set(core) - set(targets)), 6)
    buried = sorted(set(core) - set(free))
    rng.shuffle(buried)
    require(len(buried) == 20)
    # Balanced length strata across the positive and negative sets. Three extra
    # long positives have an edited sentence but no external inserted paragraph.
    changes = []
    for path in long:
        text = base.text(base.numbers[path])[:450000]
        for m in PREDICATE.finditer(text, 40000, 310000):
            if text.count(m[1]) == 1:
                changes.append((path, m.start(), m[1], m[2], m[3], m[4]))
                break
    changes = rng.sample(changes, 3)
    edits = {row[0]: row[1:] for row in changes}
    long_pool = sorted(set(long) - set(edits))
    rng.shuffle(long_pool)
    selected = long_pool[:380]
    # Pair the length quantiles to remove chance rank imbalances across seeds.
    hosts = selected[:20]
    lengths = {}
    for group in (hosts, selected[20:]):
        order = group.copy()
        rng.shuffle(order)
        lengths.update(
            {
                p: int(350000 + 150000 * (i + rng.random()) / len(order))
                for i, p in enumerate(order)
            }
        )
    lengths.update({p: rng.randint(390000, 490000) for p in edits})
    mapping = dict(zip(hosts, buried, strict=True))
    paths = selected + list(edits) + free + rng.sample(short, 125) + pr + extra
    rng.shuffle(paths)
    indices = {p: i for i, p in enumerate(paths, 1)}
    require(len(indices) == len(paths))
    offsets = {}
    native = []
    rows = []
    ranks = {True: [], False: []}
    dest = STORE / str(seed)
    dest.mkdir(parents=True)
    db = sqlite3.connect(dest / "docs.sqlite")
    db.execute("CREATE TABLE docs(id INTEGER PRIMARY KEY, name TEXT, body TEXT)")
    for path in paths:
        n = indices[path]
        raw = base.text(base.numbers[path])
        if path in lengths:
            raw = raw[: lengths[path]]
        if path in mapping:
            original = mapping[path]
            payload = special.text(special.numbers[original])
            at = rng.uniform(0.08, 0.92)
            # A paragraph, line or record boundary, never the middle of a word.
            starts = [
                m.end()
                for m in re.finditer(r"\n+", raw)
                if 0.08 <= m.end() / len(raw) <= 0.92
            ]
            require(starts)
            pos = min(starts, key=lambda x: abs(x - at * len(raw)))
            raw = (raw[:pos] + payload + "\n" + raw[pos:])[: lengths[path]]
            offsets[original] = (n, pos)
        if path in edits:
            start, prefix, old, tail, value = edits[path]
            positive = old in ("Lowers", "Decreases", "Cuts")
            new = "Raises" if positive else "Lowers"
            mark = start + 2 + len(prefix)
            require(raw[mark : mark + len(old)] == old)
            raw = raw[:mark] + new + raw[mark + len(old) :]
            line = raw[start : raw.index("\n", mark)]
            require(line.endswith(tail) and 0.08 <= start / len(raw) <= 0.92)
            direction = "上调" if positive else "下调"
            native.append(
                {
                    "question": f"请在资料中核对以「{prefix.strip()}」开头的英文标题。标题里的目标价动作是什么，调整后是多少美元？仅按该条记录回答，附目标价部分原文。",
                    "rubric": f"该条为{direction}至{value}美元，原文为 {new} {tail}。勿混淆评级与目标价。没有依据要明确说明。",
                    "atoms": [new, re.escape(value)],
                    "evidence": [[n, start, start + len(line), line]],
                }
            )
        if path in free + extra:
            raw = special.text(special.numbers[path])
            offsets[path] = (n, 0)
        ranks[path in mapping or path in edits or path in free].append(len(raw))
        db.execute("INSERT INTO docs VALUES(?,?,?)", (n, Path(path).name, raw))
        rows.append(digest([n, Path(path).name, raw]))
    db.commit()

    def remap(x):
        p, a, b, quote = x
        doc, delta = offsets[p]
        s = db.execute(
            "SELECT substr(body,?,?) FROM docs WHERE id=?", (a + delta + 1, b - a, doc)
        ).fetchone()[0]
        require(s == quote)
        return [doc, a + delta, b + delta, quote]

    questions = base.bank + special.bank
    for q in questions:
        q["evidence"] = [remap(x) for x in q["evidence"]]
    for pin in pins:
        pin["evidence"] = remap(pin["evidence"])
    db.close()
    auc = mean((a > b) + 0.5 * (a == b) for a in ranks[True] for b in ranks[False])
    require(0.45 < auc < 0.55)
    metadata = {
        "bank": questions + native,
        "needles": pins,
        "paths": rows,
        "auc": auc,
        "lengths": [len(ranks[True]), len(ranks[False])],
        "coordinates": [
            [n, d, d + len(special.text(special.numbers[p]))]
            for p, (n, d) in offsets.items()
        ],
        "db": digest(dest / "docs.sqlite"),
    }
    save(dest / "manifest.json", metadata)
    print(seed, len(rows), auc, len(native), flush=True)
    return digest(dest / "manifest.json")


def seal():
    require(not LOCK.exists())
    sig = {
        "parent": verify("pool_XL"),
        "historical": digest(ORIGINAL),
        "builder": digest(Path(__file__)),
    }
    for seed in SEEDS:
        with closing(Exam("pool_XL")) as base, closing(Exam("S5_S6")) as special:
            sig[digest(seed)] = build(seed, base, special)
    save(LOCK, sig)


class Stress(Exam):
    def __init__(self, seed):
        root = STORE / str(seed)
        sig = load(LOCK)
        require(sig["parent"] == verify() and sig["historical"] == digest(ORIGINAL))
        require(
            sig["builder"] == digest(Path(__file__))
            and sig[digest(seed)] == digest(root / "manifest.json")
        )
        info = load(root / "manifest.json")
        path = root / "docs.sqlite"
        require(digest(path) == info["db"])
        self.name = f"real-{seed}"
        self.paths = info["paths"]
        self.bank = info["bank"]
        self.needles = info["needles"]
        self.auc = info["auc"]
        self.coordinates = info["coordinates"]
        self.db = sqlite3.connect(path.as_uri() + "?mode=ro&immutable=1", uri=True)
        self.text = lru_cache(32)(self._text)
        for x in self.bank:
            for s in x["evidence"]:
                self.gold(s)
        for x in self.needles:
            self.gold(x["evidence"])

    def _text(self, n):
        require(type(n) is int and 1 <= n <= len(self.paths))
        return self.db.execute("SELECT body FROM docs WHERE id=?", (n,)).fetchone()[0]

    def documents(self):
        yield from self.db.execute("SELECT * FROM docs ORDER BY id")

    def gold(self, span):
        require(self.validate(span[:3]) == span[3])
        return span[:3]


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("action", choices=["verify", "seal"])
    if p.parse_args().action == "seal":
        seal()
    for seed in SEEDS:
        with closing(Stress(seed)) as exam:
            print(seed, len(exam.paths), exam.auc, len(exam.bank))
