"""Audit the live exports and recompute per-group copy rates in one pass per slice."""

from contextlib import closing

import ahocorasick
from freeze import digest, load, save
from judge_wire import require
from r2 import MAIN, OLD, REAL, TRACKS, exam_for, options, paths, root
from size import fingerprint


def verify_live(t, n, i):
    from dreamlite import select

    folder = paths(options(t, n, repeat=i))[0]
    w = load(folder / "write.json")
    memory = load(folder / "memory.json")
    require(digest(memory) == w["memory_sha256"])
    live = select(t).published(folder / "project.sqlite")
    require(live == memory)
    return memory


def recompute(n):
    entries = {}
    index = ahocorasick.Automaton()
    for t in TRACKS:
        for i in range(3 if n in ("pool_XL", "S5_S6") else 1):
            mem = verify_live(t, n, i)
            texts = [m["title"] + "\n" + m["text"] for m in mem]
            entries[t + "/" + str(i)] = texts
            for s in texts:
                for start in range(len(s) - 15):
                    key = s[start : start + 16]
                    index.add_word(key, key)
    index.make_automaton()
    found = set()
    with closing(exam_for(n)) as exam:
        for _, _, body in exam.documents():
            found.update(match for _, match in index.iter(body))
    out = {}
    for group, texts in entries.items():
        num = 0
        for s in texts:
            # Independently mark all covered offsets, without interval arithmetic.
            cover = bytearray(len(s))
            for start in range(len(s) - 15):
                if s[start : start + 16] in found:
                    cover[start : start + 16] = bytes([1]) * 16
            num += sum(cover)
        out[group] = [num, sum(map(len, texts))]
    return out


if __name__ == "__main__":
    rev = fingerprint()
    for n in (*MAIN, *REAL, *OLD):
        path = root() / "readback" / (n + ".json")
        if path.exists():
            continue
        if n in OLD:
            for t in TRACKS:
                verify_live(t, n, 0)
            stats = {}
        else:
            stats = recompute(n)
        require(rev == fingerprint())
        save(path, {"revision": rev, "verified": True, "copy": stats})
        print(n, len(stats), flush=True)
