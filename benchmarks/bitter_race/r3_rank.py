"""Replay the old and new content linkers against one fixed R2 initial publication."""

from contextlib import closing
from importlib.util import module_from_spec, spec_from_file_location
from types import SimpleNamespace

from freeze import ROOT, load, save
from judge_wire import require
from r2 import exam_for
from r3 import BASE
from r3_legacy import earlier, original
from r3_offline import connect


def audit():
    from dreamlite.catalog import linked
    from dreamlite.store import key

    spec = spec_from_file_location(
        "dreamlite.final_catalog", ROOT / "memorax-dreaming/src/dreamlite/catalog.py"
    )
    current = module_from_spec(spec)
    spec.loader.exec_module(current)
    output = {}
    for n in ("pool_M", "pool_L", "pool_XL"):
        with closing(exam_for(n)) as exam:
            targets = [exam.gold(exam.needles[i - 1]["evidence"])[0] for i in (4, 7)]
        for i in range(3 if n == "pool_XL" else 1):
            folder = earlier("B+", n, i)
            w = load(folder / "write.json")
            with closing(connect(folder)) as db:
                epoch = db.execute("SELECT epoch FROM authority").fetchone()[0]
                slots = {
                    key(f"batch/{epoch}/{j}/{k}")
                    for j in range(0, 112, 7)
                    for k in range(w["entries"])
                }
                records = [
                    {"title": t, "text": b}
                    for s, t, b in db.execute("SELECT slot,title,body FROM memory")
                    if s in slots
                ]
                require(records)
                windows = w["intervals"][: w["initial_intervals"]]
                selected = {d for d, _, _ in windows}
                all_ids = {r[0] for r in db.execute("SELECT id FROM docs")}
                result = {}
                for version, fn in (("R2", linked), ("R3", current.linked)):
                    ranks = {
                        d: r
                        for r, (d, p) in enumerate(
                            fn(SimpleNamespace(db=db), records, selected, all_ids), 1
                        )
                    }
                    result[version] = [
                        0 if t in selected else ranks.get(t) for t in targets
                    ]
                output[n + "/" + str(i)] = result
                print(n, i, result, flush=True)
    dest = BASE / "rank.json"
    if not dest.exists():
        save(dest, output)
    require(load(dest) == output)


if __name__ == "__main__":
    with original():
        audit()
