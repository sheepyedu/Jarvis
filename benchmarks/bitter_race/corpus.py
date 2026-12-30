"""Run from the repository root with PYTHONPATH=connectors:memorax-dreaming/src."""

import hashlib
import json
import logging
import os
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

from jarvis_connectors.dreamhost.sources import extract

HERE = Path(__file__).resolve().parent
CACHE = HERE.parents[1] / ".race_ref/bench_cache"
POOL = Path(os.environ.get("POOL_INPUTS_DIR", Path.home() / "Downloads/pool_inputs"))
MATERIALS = CACHE / "materials"
LOCK = HERE / "BENCHMARK_LOCK.json"


def sha(data):
    return hashlib.sha256(data).hexdigest()


def dump(path, data):
    path.write_text(
        json.dumps(data, ensure_ascii=False, sort_keys=True, indent=2) + "\n"
    )


def load(path):
    return json.loads(path.read_bytes())


def material(path):
    return MATERIALS / (sha(path.encode()) + ".json")


def scan(path):
    logging.disable()
    src = POOL / path
    dest = material(path)
    try:
        m = extract(src)
        dump(dest, vars(m))
        return {
            "path": path,
            "bytes": src.stat().st_size,
            "raw": m.upstream,
            "chars": len(m.text),
            "canonical": sha(dest.read_bytes()),
            "gaps": m.missing_pages,
        }
    except Exception as e:  # noqa: BLE001 - disclose only the exception type
        return {"path": path, "error": type(e).__name__}


def inventory():
    os.umask(0o077)
    if LOCK.exists():
        raise SystemExit("Tier 1 already sealed")
    MATERIALS.mkdir(parents=True, exist_ok=True)
    paths = sorted(
        p.relative_to(POOL).as_posix()
        for p in POOL.rglob("*")
        if p.is_file() and p.name != ".DS_Store"
    )
    assert len(paths) == 2476
    with ProcessPoolExecutor(5) as pool:
        rows = list(
            pool.map(scan, sorted(paths, key=lambda x: (POOL / x).stat().st_size))
        )
    dump(CACHE / "inventory.json", sorted(rows, key=lambda r: r["path"]))
    print(len(rows), "materials", sum("error" in r for r in rows), "errors")


if __name__ == "__main__":
    inventory()
