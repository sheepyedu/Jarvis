"""Query nearby unchanged headlines on the *same* R2 snapshots, both modes, both judges."""

import asyncio
import re
import sys
import time
from contextlib import closing
from types import SimpleNamespace

from freeze import digest, load, save
from judge_wire import require
from protocol import package, review
from r2 import REAL, budget, exam_for
from r3 import BASE, V2
from r3_legacy import PREVIOUS, earlier, original
from realistic import PREDICATE
from run import detached
from score import aggregate

FOLDER = BASE / "native"


def bank(exam):
    rows = []
    stats = []
    excluded = {x[0] for x in exam.coordinates} | {
        q["evidence"][0][0] for q in exam.bank[26:]
    }
    pool = []
    for d, _, text in exam.documents():
        if d in excluded or len(text) < 350000:
            continue
        for m in PREDICATE.finditer(text):
            f = m.start() / len(text)
            if 0.08 <= f <= 0.92 and text.count(m[1].strip()) == 1:
                pool.append((d, m, f))
    for old in exam.bank[26:]:
        src, start, _, edited = old["evidence"][0]
        pos = start / len(exam.text(src))
        width = len(old["question"].split("「")[1].split("」")[0])
        d, match, _ = min(
            (v for v in pool if v[0] not in excluded),
            key=lambda v, pos=pos, width=width: (
                abs(v[2] - pos) + abs(len(v[1][1]) - width) / 160
            ),
        )
        excluded.add(d)
        prefix = match[1].strip()
        direction = "下调" if match[2] in ("Lowers", "Decreases", "Cuts") else "上调"
        q = re.sub(
            "「[^」]+」",
            lambda _, prefix=prefix: "「" + prefix + "」",
            old["question"],
            count=1,
        )
        require(q != old["question"] and edited != match[0])
        rows.append(
            {
                "question": q,
                "rubric": f"该条为{direction}至{match[4]}美元，原文为 {match[2]} {match[3]}。勿混淆评级与目标价。没有依据要明确说明。",
                "atoms": [match[2], re.escape(match[4])],
                "evidence": [[d, match.start(), match.end(), match[0]]],
            }
        )
        stats.append([digest(q), len(prefix), prefix])
    counts = [0] * len(stats)
    for _, _, text in exam.documents():
        for i, row in enumerate(stats):
            counts[i] += text.count(row[-1])
    require(counts == [1] * len(rows))
    for q in rows:
        exam.gold(q["evidence"][0])
    return rows


def seal():
    for n in REAL:
        path = FOLDER / n / "bank.json"
        with closing(exam_for(n)) as e:
            data = bank(e)
            if not path.exists():
                save(path, data)
            require(data == load(path))
            print(n, digest(path), flush=True)


async def run():
    from dreamlite import select

    answers = {"A": asyncio.Semaphore(2), "B+": asyncio.Semaphore(2)}
    judges = asyncio.Semaphore(2)

    async def trial(t, n):
        parent = earlier(t, n)
        mem = load(parent / "memory.json")
        project = parent / "project.sqlite"
        snap = digest(project)
        path = FOLDER / n / t
        questions = path.parent / "bank.json"
        key = digest([V2, PREVIOUS, t, n, digest(questions), digest(mem), snap])
        a = select(t)
        with closing(exam_for(n)) as e:
            e.bank = load(questions)
            cfg = budget(n)

            async def one(m, i, q):
                f = path / m / f"{i:02}.json"
                sig = digest([key, m, q["question"], i])
                if not f.exists():
                    async with answers[t]:
                        start = time.monotonic()
                        if m == "hybrid":
                            row = await a.hybrid(project, q["question"], cfg.copy())
                        else:
                            supplied = a.prepare(mem, q["question"], cfg)
                            row = await detached(
                                SimpleNamespace(track=t), supplied, q["question"]
                            )
                            require(row["shown"] == supplied)
                        require(row["memory_chars"] <= cfg["pure"])
                        require(package(e, i, row)["citation_audit"]["grounded"])
                        for item in row["shown"]:
                            if item["id"].startswith("M"):
                                require(item in mem)
                            else:
                                require(e.validate(item["spans"][0]) == item["text"])
                        save(f, dict(row, key=sig, seconds=time.monotonic() - start))
                r = load(f)
                require(r["key"] == sig)
                bundle = package(e, i, r)
                async with judges:
                    await asyncio.gather(
                        *(
                            review(f.parent / j / f.name, j, digest(f), bundle, V2)
                            for j in ("DS", "Astra")
                        )
                    )
                print("done", n, t, m, i, flush=True)

            modes = ("hybrid", "pure")
            await asyncio.gather(
                *(one(m, i, q) for m in modes for i, q in enumerate(e.bank))
            )
            require(digest(project) == snap)
            result = {m: aggregate(e, path, m, key, V2) for m in modes}
            result.update(key=key, snapshot=snap)
            if not (path / "result.json").exists():
                save(path / "result.json", result)
            require(result == load(path / "result.json"))

    await asyncio.gather(*(trial(t, n) for n in REAL for t in ("A", "B+")))


if __name__ == "__main__":
    if sys.argv[1:] == ["seal"]:
        seal()
    else:
        with original():
            asyncio.run(run())
