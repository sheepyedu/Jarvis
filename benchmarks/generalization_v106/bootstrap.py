"""Optional cold-room reconstruction using only the authorized originals and this branch.

Makes a separate, private evaluator tree. No paths under the release checkout or
the old benchmark caches are overwritten. The historical files here are only
the selector inputs required by exam.py, not reconstructed exams or runs.
"""

import argparse
import hashlib
import json
import logging
import os
import shutil
import subprocess
import sys
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

from jarvis_connectors.dreamhost.sources import extract

SOURCE = Path(__file__).resolve().parent
POOL = Path(os.getenv("POOL_INPUTS_DIR", Path.home() / "Downloads/pool_inputs"))


def sha(raw):
    return hashlib.sha256(raw).hexdigest()


def write(file, data):
    file.parent.mkdir(parents=True, exist_ok=True)
    file.write_text(
        json.dumps(data, ensure_ascii=False, sort_keys=True, indent=2) + "\n"
    )


def prepare(pair):
    logging.disable()
    name, cache = pair
    dest = cache / "materials" / (sha(name.encode()) + ".json")
    parsed = extract(POOL / name)
    write(dest, vars(parsed))
    return dict(
        path=name,
        raw=parsed.upstream,
        chars=len(parsed.text),
        canonical=sha(dest.read_bytes()),
        gaps=parsed.missing_pages,
    )


def run(folder, threads):
    assert not folder.exists()
    folder.mkdir(mode=0o700, parents=True)
    controller = folder / "benchmarks" / SOURCE.name
    controller.mkdir(parents=True)
    for item in [*SOURCE.glob("*.py"), *SOURCE.glob("*.json")]:
        shutil.copyfile(item, controller / item.name)
    (controller.parent / "dreaming_eval").symlink_to(
        SOURCE.parent / "dreaming_eval", target_is_directory=True
    )
    cache = folder / ".race_ref/bench_cache"
    names = sorted(
        p.relative_to(POOL).as_posix()
        for p in POOL.rglob("*")
        if p.is_file() and p.name != ".DS_Store"
    )
    assert len(names) == 2476
    with ProcessPoolExecutor(threads) as pool:
        rows = list(pool.map(prepare, ((n, cache) for n in names)))
    ref = json.loads((SOURCE / "cohorts.json").read_text())
    signature = [[sha(r["path"].encode()), r["raw"]] for r in rows]
    assert sha(json.dumps(signature, sort_keys=True).encode()) == ref["inventory"]
    write(cache / "inventory.json", rows)
    by_hash = {sha(n.encode()): n for n in names}
    write(
        cache / "selection.json",
        {
            "core": [by_hash[k] for k in ref["core"]],
            "pr": [[by_hash[k] for k in group] for group in ref["pr"]],
        },
    )
    for seed, coords in ref["prior_keys"].items():
        bank = []
        for i, a, b in coords:
            file = cache / "materials" / (sha(names[i].encode()) + ".json")
            bank.append({"question": json.loads(file.read_bytes())["text"][a:b]})
        write(cache / "realistic" / seed / "manifest.json", {"bank": bank})
    subprocess.run([sys.executable, controller / "rebuild.py", "--init"], check=True)
    print(
        "Verified cold reconstruction. Point G at the new benchmarks/generalization_v106 folder."
    )


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser()
    parser.add_argument("fresh_folder", type=Path)
    parser.add_argument("--threads", type=int, default=3)
    args = parser.parse_args()
    run(args.fresh_folder.resolve(), args.threads)
