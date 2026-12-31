"""Report where evidence fell out. No changes to candidate selection."""

import re
import sqlite3
from collections import Counter
from contextlib import closing
from pathlib import Path

from dreamlite.catalog import sample_text, shifts
from exam import HERE, HOME, SETS, eligible, load, path, rows, save, selection, text
from seal import verify


def peak_audit(s):
    result = []
    bank = load(HOME / s / "bank.json")
    with closing(sqlite3.connect(HOME / s / "corpus.db")) as db:
        for t in bank:
            ((n, a, b),) = t["evidence"]
            raw = db.execute("select body from docs where id=?", (n,)).fetchone()[0]
            ranked = shifts(raw)
            local = [
                i + 1 for i, (_, p) in enumerate(ranked) if p - 80 < b and p + 82 > a
            ]
            tag = re.search(r"RX[0-9]{6}", raw[a:b])
            sample = sample_text(raw, 6000)
            result.append(
                {
                    "local_top8": min(local, default=None),
                    "in_link_sample": tag[0] in sample if tag else None,
                    "unique_key": raw.count(tag[0]) == 1 if tag else None,
                    "cjk_per_mille": round(
                        len(re.findall("[一-龥]", raw)) / len(raw) * 1000
                    ),
                }
            )
    return result


def novelty():
    prev = [HOME.parent / f"{s}.json" for s in ("pool", "special")]
    old = [load(p) for p in prev] if all(p.exists() for p in prev) else []
    core = [text(i) for i in range(len(rows)) if path(i) in selection["core"]]
    ds = load(HERE / "selectors.json")
    allids = []
    output = {
        "eligible": len(eligible),
        "excluded": len(rows) - len(eligible),
        "eligible_formats": dict(Counter(Path(path(i)).suffix for i in eligible)),
    }
    for name, items in ds.items():
        meta = load(HOME / name / "docs.json")
        ids = meta["inventory"]
        assert set(ids) <= set(eligible)
        allids.extend(ids)
        keys = set()
        for _, _, entities, _ in items:
            for d, a, b in entities:
                keys.add(text(d)[a:b])
        output[name] = {
            "key_strings": len(keys),
            "in_past_questions": sum(
                any(k in t["question"] for bank in old for t in bank) for k in keys
            )
            if old
            else None,
            "in_core": sum(any(k in t for t in core) for k in keys),
            "evidence_formats": dict(
                Counter(Path(path(ids[i - 1])).suffix for i in meta["labels"])
            ),
            "minmax": [min(meta["sizes"]), max(meta["sizes"])],
        }
    output["unique_raw"] = len({rows[i]["raw"] for i in allids})
    return output


if __name__ == "__main__":
    print(verify())
    data = {"novelty": novelty()}
    for case in SETS[5:10]:
        data[case] = peak_audit(case)
        print(case, Counter(x["local_top8"] for x in data[case]))
    save(HOME / "mechanism.json", data)
