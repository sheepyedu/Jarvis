"""Offline completeness and integrity check for strict Jarvis E2E evidence.

This detects missing or changed files, not forgery of the entire evidence directory.
"""

import argparse
import hashlib
import json
import re
import struct
import sys
from pathlib import Path

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from e2e.ax_driver import valid_png
from e2e.runner import discover
from simulators import bounded_read, strict_json


def require(value, message):
    if not value:
        raise ValueError(message)


def verify(folder, *, full=False, repeat=None):
    root = Path(folder).resolve(strict=True)
    report = strict_json(bounded_read(root / "report.json", 64 << 20))
    require(
        report["completed"] is True and report["strict"] is True,
        "Need a completed strict report",
    )
    cases = report["scenarios"]
    summary = report["summary"]
    require(
        len(cases) > 0
        and len(cases) == report["expected"] == summary["total"] == summary["passed"],
        "Incomplete or failed scenarios",
    )
    require(
        all(summary[k] == 0 for k in ("skipped_checks", "partial", "failed")),
        "A check was skipped or failed",
    )
    seen = set()
    images = set()
    checks = 0
    for case in cases:
        sid, attempt = case["id"], case["iteration"]
        require(
            isinstance(sid, str)
            and re.fullmatch("[0-9]{2}", sid)
            and type(attempt) is int
            and attempt > 0,
            "Invalid run identity",
        )
        require((sid, attempt) not in seen, "Duplicate run")
        seen.add((sid, attempt))
        require(
            case["status"] == "pass"
            and not case.get("error")
            and not case.get("traceback"),
            "Scenario failed",
        )
        require(
            case["assertions"]
            and all(a["status"] == "pass" for a in case["assertions"]),
            "Invalid assertions",
        )
        checks += len(case["assertions"])
        metrics = case["metrics"]
        captures = case["screenshots"]
        manifest = metrics.get("screens", {})
        dims = metrics.get("screenshot_pixels", {})
        require(
            len(captures) == len(manifest)
            and set(captures) == set(manifest) == set(dims),
            "Capture manifest mismatch",
        )
        if sid in {"01", "02", "03", "04", "05", "07", "08"}:
            require(captures, "Missing journey screenshots")
        if sid == "06":
            require(
                metrics.get("release_app_present") is True
                and metrics.get("distribution_exit_code") == 0
                and re.fullmatch("[0-9a-f]{64}", metrics.get("release_sha256", "")),
                "Missing distribution audit",
            )
        for name in captures:
            require(
                re.fullmatch(r"[0-9]{2}(?:-[0-9]{2,})?/[a-zA-Z0-9_-]+\.png", name)
                and name not in images,
                "Invalid or duplicate capture path",
            )
            path = root / name
            require(path.resolve() == path, "Linked evidence")
            images.add(name)
            raw = bounded_read(path, 200_000_000)
            require(
                valid_png(raw)
                and list(struct.unpack_from(">II", raw, 16)) == dims[name]
                and hashlib.sha256(raw).hexdigest() == manifest[name]["sha256"],
                "Corrupt or changed capture " + name,
            )
    runs = max(n for _, n in seen)
    require(repeat is None or runs == repeat, "Unexpected repeat count")
    ids = {m.SCENARIO_ID for m in discover([])} if full else {sid for sid, _ in seen}
    require(len(ids) * runs == len(cases), "Incomplete selection")
    require(
        seen == {(sid, n) for sid in ids for n in range(1, runs + 1)},
        "Missing iterations",
    )
    for case in cases:
        folder = case["id"] + (f"-{case['iteration']:02d}" if runs > 1 else "")
        require(
            all(name.startswith(folder + "/") for name in case["screenshots"]),
            "Wrong evidence folder",
        )
    return {
        "scenarios": len(cases),
        "iterations": runs,
        "assertions": checks,
        "captures": len(images),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument(
        "--full",
        action="store_true",
        help="Require every currently registered scenario",
    )
    parser.add_argument("--repeat", type=int)
    args = parser.parse_args()
    try:
        result = verify(args.directory, full=args.full, repeat=args.repeat)
    except (ValueError, OSError, KeyError, TypeError, AttributeError) as exc:
        parser.error(str(exc))
    print(json.dumps(result))


if __name__ == "__main__":
    main()
