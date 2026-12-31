"""Re-create the locked inputs in an empty folder, without touching stored answers."""

import argparse
import re
import tempfile
import zipfile
from pathlib import Path

import exam


def build(dst):
    assert not dst.exists() or not list(dst.iterdir())
    dst.mkdir(mode=0o700, parents=True, exist_ok=True)
    exam.HOME = dst
    exam.build()
    # Office archive clocks are not model input. Restore the original synthetic
    # file metadata too, so the *entire* byte commitment can be reproduced.
    lock = exam.load(exam.HERE / "LOCK.json")
    for filename in ("contract.docx", "stock.xlsx"):
        path = dst / "inputs" / filename
        tmp = path.with_suffix(".new")
        with zipfile.ZipFile(path) as source, zipfile.ZipFile(tmp, "w") as output:
            for info in source.infolist():
                data = source.read(info)
                info.date_time = (2026, 12, 30, 11, 59, 44)
                if info.filename == "docProps/core.xml":
                    data = re.sub(
                        rb"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ",
                        b"2026-12-30T03:59:45Z",
                        data,
                    )
                output.writestr(info, data)
        tmp.replace(path)
    for items, parent in [
        (lock["files"], dst),
        (lock["bundle_inputs"], dst / "inputs"),
        (lock["scripts"], exam.HERE),
    ]:
        for key, expected in items.items():
            assert exam.sha(parent / key) == expected, key
    exam.save(dst / "seal.json", lock)
    print("verified", exam.digest(lock))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--init",
        action="store_true",
        help="Populate the original private path only if empty.",
    )
    if parser.parse_args().init:
        build(exam.HOME)
    else:
        with tempfile.TemporaryDirectory() as d:
            build(Path(d))
