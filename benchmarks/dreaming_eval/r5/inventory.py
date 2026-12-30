"""Local-only import inventory. No raw text, filenames or paths in the exported report."""

import gc
import json
import logging
import re
import sys
import time
import warnings
from collections import Counter
from pathlib import Path
from uuid import uuid4

from jarvis_connectors.dreamhost.sources import extract


def inspect(pool):
    logging.disable(logging.CRITICAL)
    warnings.simplefilter("ignore")
    counts = Counter(p.suffix.lower() for p in pool.rglob("*") if p.is_file())
    result = {}
    for ext in (".pdf", ".xlsx", ".docx", ".csv", ".md", ".txt"):
        rows = Counter()
        start = time.monotonic()
        for i, path in enumerate(sorted(pool.rglob("*" + ext))):
            try:
                m = extract(path)
                chunks = [c for _, cs in m.library(str(uuid4()), 1) for c in cs]
                assert "".join(c.text for c in chunks) == m.text
                rows["ok"] += 1
                rows["chars"] += len(m.text)
                rows["blocks"] += len(chunks)
                if m.missing_pages:
                    rows["mixed_pdf"] += 1
                    rows["missing_pages"] += len(m.missing_pages)
                if ext == ".xlsx":
                    rows["formulas"] += len(re.findall(r"\[cache=", m.text))
                    rows["uncached"] += m.text.count("[cache=uncached]")
            except AssertionError:
                raise
            except Exception as exc:  # noqa: BLE001 - offline format failures are counts only
                code = {
                    "Scanned PDF": "no_text",
                    "Encrypted or oversized PDF": "protected_or_oversized",
                    "Material too large": "oversized",
                    "File too large": "oversized",
                }.get(str(exc), type(exc).__name__)
                rows[code] += 1
            if i % 25 == 0:
                gc.collect()
        result[ext] = {
            "input": counts[ext],
            "seconds": round(time.monotonic() - start, 2),
            **rows,
        }
        print(ext, result[ext], file=sys.stderr, flush=True)
    return {"all_files": sum(counts.values()), "supported": result}


if __name__ == "__main__":
    print(json.dumps(inspect(Path(sys.argv[1])), indent=2))
