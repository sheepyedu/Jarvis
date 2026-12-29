"""Build the private manifests and verify the single-use public lock."""

import argparse
import os
import re
from dataclasses import replace

from corpus import CACHE, HERE, LOCK, POOL, dump, load, material, sha
from jarvis_connectors.dreamhost.ledger import Project, decode_material
from jarvis_connectors.dreamhost.sources import MAX_TEXT

SIZES = {"pool_S": 112, "pool_M": 277, "pool_L": 497, "pool_XL": 2476, "S5_S6": 33}
PRIVATE = ("inventory", "selection", "needles", "pool", "special")
SCRIPTS = (
    "corpus.py",
    "freeze.py",
    "protocol.py",
    "lifecycle.py",
    "run.py",
    "score.py",
)


def slices(rows, selection):
    all_paths = {r["path"] for r in rows}
    pr = selection["pr"]
    included = (
        selection["core"]
        + [item for group in pr for item in group]
        + selection["visual"]
    )
    if (
        len(all_paths) != 2476
        or len(selection["core"]) != 30
        or list(map(len, pr)) != [16] * 3
        or len(set(included)) != len(included)
    ):
        raise ValueError("Bad strata")
    noise = sorted(
        all_paths - set(included), key=lambda x: sha(("bitter-1/" + x).encode())
    )
    manifests = {}
    for name, count in SIZES.items():
        paths = (
            selection["special"]
            if name == "S5_S6"
            else included + noise[: count - len(included)]
        )
        if len(set(paths)) != count or not set(paths) <= all_paths:
            raise ValueError("Invalid slice")
        manifests[name] = sorted(paths, key=lambda x: sha(("order/" + x).encode()))
    return manifests


def build():
    rows, selection = [load(CACHE / f"{k}.json") for k in PRIVATE[:2]]
    manifests = slices(rows, selection)
    variant = selection["variant"]
    inventory = {r["path"]: r for r in rows}
    for path, row in inventory.items():
        if (
            sha((POOL / path).read_bytes()) != row["raw"]
            or sha(material(path).read_bytes()) != row["canonical"]
        ):
            raise ValueError("Changed material")
    for name, paths in manifests.items():

        def items(paths=paths, name=name):
            for path in paths:
                m = decode_material(material(path).read_bytes())
                if name == "S5_S6" and path == variant["source"]:
                    tail = variant["append"]
                    assert m.text.endswith("\n")
                    m = replace(
                        m,
                        text=m.text + tail,
                        anchors=m.anchors + ((len(m.text), "derived turn"),),
                        upstream=sha((m.upstream + tail).encode()),
                    )
                # One document per file, retaining host chunk size and verified offsets.
                yield sha(path.encode()), replace(m, section=MAX_TEXT)

        dump(CACHE / f"{name}.json", paths)
        root = CACHE / "templates" / name
        project = Project.create(root, name)
        ids = project.add(project.version(), items())
        dump(root / "ids.json", dict(zip(paths, ids, strict=True)))
        print(name, len(ids), flush=True)


def template(name):
    root = CACHE / "templates" / name
    (db,) = root.glob("*.sqlite3")
    return db


def validate_gold():
    for name, count in SIZES.items():
        special = name == "S5_S6"
        questions = load(CACHE / ("special.json" if special else "pool.json"))
        needles = load(CACHE / "needles.json")
        paths = load(CACHE / f"{name}.json")
        variant = load(CACHE / "selection.json")["variant"]
        assert len(questions) == (16 if special else 10) and len(needles) == 11
        assert len(paths) == len(set(paths)) == count
        for q in questions + needles:
            for pattern in q["atoms"]:
                re.compile(pattern)
            spans = q["evidence"] if "question" in q else [q["evidence"]]
            for path, left, right, quote in spans:
                assert path in paths
                text = load(material(path))["text"]
                if special and path == variant["source"]:
                    text += variant["append"]
                assert 0 <= left < right <= len(text) and text[left:right] == quote


def signature(full=False):
    from protocol import JUDGE

    lock = {
        "version": 1,
        "algorithm": "sha256",
        "manifest_format": "UTF-8 sorted-key indent=2 JSON + LF, relative paths in frozen order",
        "sizes": SIZES,
        "seed": "bitter-1",
        "judge": sha(JUDGE.encode()),
        "transport": sha(
            (
                HERE.parents[1] / "connectors/jarvis_connectors/dreamhost/foreground.py"
            ).read_bytes()
        ),
        "scripts": {s: sha((HERE / s).read_bytes()) for s in SCRIPTS},
        "private": {
            s: sha((CACHE / f"{s}.json").read_bytes()) for s in (*PRIVATE, *SIZES)
        },
        "identities": {
            s: sha((template(s).parent / "ids.json").read_bytes()) for s in SIZES
        },
    }
    if full:
        lock["templates"] = {s: sha(template(s).read_bytes()) for s in SIZES}
    return lock


def verify(name=None):
    locked = load(LOCK)
    actual = signature()
    if name and sha(template(name).read_bytes()) != locked["templates"][name]:
        raise ValueError("Template changed")
    if actual != {k: v for k, v in locked.items() if k != "templates"}:
        raise ValueError("Invalid benchmark lock")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=["build", "seal", "verify"])
    args = parser.parse_args()
    os.umask(0o077)
    if args.action == "verify":
        for name in SIZES:
            verify(name)
        validate_gold()
    elif LOCK.exists():
        raise SystemExit("Tier 1 already sealed")
    elif args.action == "build":
        build()
        validate_gold()
    else:
        validate_gold()
        data = signature(full=True)
        with LOCK.open("x") as out:
            import json

            json.dump(data, out, sort_keys=True, indent=2)
            out.write("\n")
