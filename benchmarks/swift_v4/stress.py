"""Synthetic retrieval challenge with conflicting revisions, near IDs and negatives.

Only document text and query strings cross the writer-independent test boundary.
The scorer retains expected IDs, scalar offsets and version labels.
"""

import argparse
import json
import random
import subprocess
import tempfile
from collections import Counter
from pathlib import Path

SEED = 1077631
PER_GROUP = 24


def generate():
    rng = random.Random(SEED)
    rows = []
    tasks = []
    identifiers = rng.sample(range(10000, 99000), 8 * PER_GROUP)
    for source in ("en", "zh"):
        for query in ("en", "zh"):
            group = source + "_" + query
            for i in range(PER_GROUP):
                stem = rng.choice(("AC", "NORTH", "PL", "IV", "MTX"))
                case = f"{stem}-{identifiers.pop()}1"
                absent = f"{stem}-{identifiers.pop()}5"
                nearby = case[:-1] + "2"
                old, new, other = rng.sample(range(100, 9999), 3)
                if source == "en":
                    filler = (
                        "Review completed. Confirm dates with the operations team.\r\n"
                    )
                    fact = f"Final settlement {case} — refund GBP {new} to the buyer within ten days."
                    draft = f"Withdrawn draft: settlement {case}, charge GBP {old}."
                    release = f"{case}: preliminary figures in circulation. "
                else:
                    filler = "复核已完成。业务日期待交付组确认。\r\n"
                    fact = f"最终结算 {case}，须在十天内向买方退款 {new} 英镑。"
                    draft = f"作废草案：结算 {case} 拟收取 {old} 英镑。"
                    release = f"{case} 批次的初步材料正在传阅。"
                size = (1601, 12001, 64001, 250000)[i % 4]
                pct = rng.uniform(0.05, 0.95)
                original = (filler * (size // len(filler) + 1))[:size]
                prefix = "👨‍👩‍👧 e\u0301\n" + original[: int(size * pct)] + "\n"
                start = len(prefix)
                body = prefix + fact + "\n" + original[int(size * pct) :]
                before, after = fact.split(case)
                rows.append((case, "final", body))
                rows.append((case, "draft", draft))
                rows.append((case, "release", release * rng.randint(2, 6)))
                rows.append(
                    (
                        nearby,
                        "near",
                        nearby.join((before, after.replace(str(new), str(other)))),
                    )
                )
                template = (
                    "For case {}, what is the amount and payment direction in the final settlement?"
                    if query == "en"
                    else "请核对 {} 的最终结算金额和款项方向。"
                )
                tasks.append(
                    (group, template.format(case), case, start, start + len(fact))
                )
                if i % 3 == 0:
                    tasks.append(("absent", template.format(absent), absent, 0, 0))
    rng.shuffle(rows)
    rng.shuffle(tasks)
    return rows, tasks


def short_updates():
    """Reverse the length bias. The effective notice is the shortest file."""
    rng = random.Random(SEED + 1)
    rows = []
    tasks = []
    identifiers = rng.sample(range(100000, 999999), 48)
    for language in ("en", "zh"):
        for query in ("en", "zh"):
            for _ in range(12):
                code = f"RAIL-{identifiers.pop()}"
                old, new = rng.sample(["Oslo", "Lyon", "Lima", "Bern", "Bath"], 2)
                if language == "en":
                    final = f"{code} updated arrival station: {new}."
                    draft = f"Obsolete timetable for {code}. Train terminates in {old}."
                    bulletin = (
                        f"Additional baggage restrictions apply to {code} on Saturdays."
                    )
                    filler = "For assistance, see the travel desk before boarding. Check ticket class and route."
                else:
                    final = f"{code} 最新到达站为 {new}。"
                    draft = f"过期时刻表，{code} 终点为 {old}。"
                    bulletin = f"每周六 {code} 班次另有限制，请核对行李重量。"
                    filler = "如有疑问请前往客服中心，出发前核对客票信息以及线路名称。"
                rows.append(
                    (code, "draft", draft + ("\n" + filler) * rng.randint(50, 300))
                )
                rows.append((code, "release", (bulletin + "\n") * rng.randint(5, 20)))
                rows.append((code, "final", final))
                question = (
                    f"What is the updated arrival station for {code}?"
                    if query == "en"
                    else f"{code} 的最新到达站是哪里？"
                )
                tasks.append(
                    (f"short_{language}_{query}", question, code, 0, len(final))
                )
    rng.shuffle(rows)
    rng.shuffle(tasks)
    return rows, tasks


def run(binary):
    for make in (generate, short_updates):
        rows, tasks = make()
        score_run(binary, rows, tasks)


def score_run(binary, rows, tasks):
    header = {"documents": len(rows), "questions": [t[1] for t in tasks]}
    with tempfile.TemporaryDirectory() as tmp:
        env = {
            "HOME": tmp,
            "CFFIXED_USER_HOME": tmp,
            "TMPDIR": tmp + "/",
            "PATH": "/usr/bin:/bin",
        }
        with subprocess.Popen(
            [binary, "--frozen"],
            env=env,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            text=True,
            encoding="utf-8",
        ) as process:
            print(json.dumps(header), file=process.stdin)
            for number, (_, _, text) in enumerate(rows, 1):
                doc = {"id": number, "title": "report.txt", "body": text}
                print(json.dumps(doc, ensure_ascii=False), file=process.stdin)
            process.stdin.close()
            results = [json.loads(line) for line in process.stdout]
            if process.wait() or len(results) != len(tasks):
                raise RuntimeError("Incomplete test run")

    scores = {}
    for (group, _, case, lo, hi), result in zip(tasks, results):
        score = scores.setdefault(group, Counter())
        score["n"] += 1
        hits = result["windows"]
        score["empty"] += int(not hits)
        for rank, (doc, start, end) in enumerate(hits, 1):
            key, version, _ = rows[doc - 1]
            if key != case:
                score["foreign"] += 1
                continue
            if rank == 1:
                score[version + "_first"] += 1
            if version == "final" and start <= lo and end >= hi:
                score["full_top5"] += 1
    print(f"documents={len(rows)} queries={len(tasks)}")
    for group in sorted(scores):
        print(group, json.dumps(scores[group], sort_keys=True))
    for group, marks in scores.items():
        required = "empty" if group == "absent" else "full_top5"
        if marks["foreign"] or marks[required] != marks["n"]:
            raise RuntimeError("Missing evidence or incorrect identifier")
        if group.endswith(("en_en", "zh_zh")) and marks["final_first"] != marks["n"]:
            raise RuntimeError("Same-language update lost to a repeated identifier")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    run(parser.parse_args().binary.resolve())
