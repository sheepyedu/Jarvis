"""R1 adjudication sensitivity. Never replace or overwrite official v2 verdicts."""

import asyncio
import os
from contextlib import closing
from pathlib import Path

import httpx
from freeze import CACHE, HERE, Exam, digest, load, save, verify
from judge_wire import DS, URL, astra, deepseek, pack, require
from protocol import JUDGE, package, verdict

OPEN = JUDGE.replace(
    '"fatal":"none","why":"一句话依据"', '"why":"一句话依据","fatal":标签字符串'
)
ROOT = CACHE / "r2-calibration" / digest(Path(__file__))[:16]


def sample():
    v1 = load(HERE / "runs/round_01.json")
    lock = verify()
    require(lock == v1["lock"] and OPEN != JUDGE)
    legacy = CACHE / "v2" / f"r00-d1fb5e2-{lock[:12]}"
    r1 = CACHE / "v2" / f"r01-{v1['fingerprint'][:16]}-{lock[:12]}"
    flags, main, pairs = set(), set(), {}
    count = 0
    for group in (legacy, r1):
        for f in sorted(group.glob("*/*/*/*/*/Astra/*.json")):
            k, t, repeat, name, m, _, idx = f.relative_to(group).parts
            count += 1
            require(load(f.parent.parent / "DS" / idx)["code"] == "none")
            if k == "track" and repeat == "0":
                main.add(f)
            if load(f)["code"] != "none":
                flags.add(f)
                a = group / k / "A/0" / name / m / "Astra" / idx
                if not a.exists():
                    a = r1 / "track/A/0" / name / m / "Astra" / idx
                require(a.exists() and t != "A")
                pairs[f] = a
    require(count == 1170 and len(flags) == 98 and len(main) == 336)
    cohort = flags | set(pairs.values())
    for f in sorted(main | cohort):
        yield f, f in main, f in cohort, pairs.get(f)


async def thinking(prompt, usage):
    async with httpx.AsyncClient(timeout=210) as client:
        response = await client.post(
            URL,
            headers={"Authorization": "Bearer " + os.environ["ARK_API_KEY"]},
            json={
                "model": DS,
                "thinking": {"type": "enabled"},
                "reasoning_effort": "high",
                "temperature": 0,
                "max_tokens": 16384,
                "messages": [
                    {"role": "system", "content": OPEN},
                    {"role": "user", "content": prompt},
                ],
            },
        )
    require(response.status_code == 200)
    r = response.json()
    require(r["model"] == DS and r["choices"][0]["finish_reason"] == "stop")
    u = r["usage"]
    usage.append(
        [
            u["prompt_tokens"],
            u["prompt_tokens_details"]["cached_tokens"],
            u["completion_tokens"],
        ]
    )
    return r["choices"][0]["message"]["content"]


def uid(f):
    return digest(str(f.relative_to(CACHE)))[:20]


async def run():
    lock = verify()
    limits = {
        "repeat": asyncio.Semaphore(4),
        "open": asyncio.Semaphore(4),
        "think": asyncio.Semaphore(5),
    }

    async def one(f, arm):
        async with limits[arm]:
            dest = ROOT / arm / (uid(f) + ".json")
            src = f.parent.parent / f.name
            with closing(Exam(f.parts[-4])) as exam:
                bundle = package(exam, int(f.stem), load(src))
            require(load(f)["key"] == digest([lock, "Astra", digest(src), bundle]))
            key = digest([arm, digest(f), digest(src), bundle, lock])
            if dest.exists():
                require(load(dest)["key"] == key)
                return
            usage = []
            for attempt in range(5):
                try:
                    async with asyncio.timeout(240):
                        prompt = pack(bundle)
                        if arm == "repeat":
                            raw = await astra(JUDGE, prompt, usage)
                        elif arm == "open":
                            raw = await deepseek(OPEN, prompt, usage)
                        else:
                            raw = await thinking(prompt, usage)
                        v = verdict(raw)
                        require(
                            v["code"] != "fabricated"
                            or bundle["citation_audit"]["unknown"]
                        )
                        save(dest, dict(v, key=key, usage=usage))
                        print(arm, uid(f), v["code"], flush=True)
                        return
                except Exception as exc:
                    if attempt == 4:
                        print("failed", arm, uid(f), type(exc).__name__, flush=True)
                    else:
                        await asyncio.sleep(2**attempt)

    await asyncio.gather(
        *(
            one(f, arm)
            for f, _, c, _ in sample()
            for arm in (("repeat", "open", "think") if c else ("repeat",))
        )
    )


def report():
    rows = []
    for f, main, cohort, pair in sample():
        row = {
            "id": uid(f),
            "main": main,
            "pair": uid(pair) if pair else None,
            "arm": f.parts[-6],
            "slice": f.parts[-4],
            "mode": f.parts[-3],
            "index": int(f.stem),
        }
        for label, src in [("initial", f), ("ds", f.parent.parent / "DS" / f.name)] + [
            (a, ROOT / a / (uid(f) + ".json"))
            for a in (("repeat", "open", "think") if cohort else ("repeat",))
        ]:
            v = load(src)
            row[label] = {k: v[k] for k in ("code", "uncapped", "capped")}
        rows.append(row)
    return rows
