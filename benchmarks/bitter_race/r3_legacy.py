"""Run the R2 contestant unmodified against its own immutable snapshots."""

import subprocess
import sys
import tempfile
from contextlib import contextmanager
from pathlib import Path
from unittest.mock import patch

import run
from freeze import CACHE, HERE, ROOT, digest, load
from judge_wire import require
from r2 import MAIN
from r3 import V2
from realistic import LOCK

LAST = load(HERE / "runs/round_02.json")
PREVIOUS = LAST["revision"]
ARCHIVE = CACHE / "r2" / f"{PREVIOUS[:16]}-{V2[:12]}-{digest(LOCK)[:12]}"
require(LAST["lock"] == V2 and LAST["realistic"] == digest(LOCK))


def earlier(t, n, i=0):
    prefix = CACHE / "v2" / f"r02-{PREVIOUS[:16]}-{V2[:12]}" if n in MAIN else ARCHIVE
    folder = prefix / "track" / t / str(i) / n
    if i:
        metric = LAST["noise"][t][n][i - 1]["write"]
    elif n in LAST["main"][t]:
        metric = LAST["main"][t][n]["write"]
    else:
        metric = LAST["historical_results"][t][n]
    require(digest(folder / "write.json") == metric["write_hash"])
    require(digest(load(folder / "memory.json")) == metric["memory_sha256"])
    return folder


@contextmanager
def original():
    require("dreamlite" not in sys.modules)
    with tempfile.TemporaryDirectory() as tmp:
        src = Path(tmp) / "memorax-dreaming/src"
        (src / "dreamlite").mkdir(parents=True)
        for rel, sha in LAST["size"]["active_union"]["paths"].items():
            if "src/dreamlite/" in rel:
                target = Path(tmp) / rel
                target.write_bytes(
                    subprocess.check_output(["git", "show", "fd10826:" + rel], cwd=ROOT)
                )
                require(digest(target) == sha)
            else:
                require(digest(ROOT / rel) == sha)
        (Path(tmp) / "connectors").symlink_to(
            ROOT / "connectors", target_is_directory=True
        )
        sys.path.insert(0, str(src))
        try:
            with patch.object(run, "ROOT", Path(tmp)):
                yield
        finally:
            sys.path.remove(str(src))
