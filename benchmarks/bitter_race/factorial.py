"""Disentangle template order, literal default, sampling and reasoning on fixed payloads."""

import asyncio
from contextlib import closing
from pathlib import Path
from unittest.mock import patch

import calibrate
from freeze import Exam, digest, load, save, verify
from judge_wire import deepseek, pack, require
from protocol import JUDGE, package, verdict

HERE = calibrate.ROOT / ("factor-" + digest(Path(__file__))[:12])
NO_DEFAULT = JUDGE.replace('"fatal":"none"', '"fatal":标签字符串')
ARMS = (
    ("again", JUDGE, False),
    ("placeholder", NO_DEFAULT, False),
    ("original_on", JUDGE, True),
    ("placeholder_on", NO_DEFAULT, True),
)


async def run():
    guard = asyncio.Semaphore(4)
    lock = verify()

    async def one(f, arm, rules, enabled):
        key = calibrate.uid(f)
        dest = HERE / arm / (key + ".json")
        async with guard:
            src = f.parent.parent / f.name
            with closing(Exam(f.parts[-4])) as exam:
                bundle = package(exam, int(f.stem), load(src))
            require(load(f)["key"] == digest([lock, "Astra", digest(src), bundle]))
            sig = digest([arm, rules, enabled, digest(f), digest(src), bundle])
            if dest.exists():
                require(load(dest)["key"] == sig)
                return
            usage = []
            for i in range(4):
                try:
                    async with asyncio.timeout(240):
                        text = await (
                            calibrate.thinking(pack(bundle), usage)
                            if enabled
                            else deepseek(rules, pack(bundle), usage)
                        )
                        v = verdict(text)
                        require(
                            v["code"] != "fabricated"
                            or bundle["citation_audit"]["unknown"]
                        )
                        save(dest, dict(v, key=sig, usage=usage))
                        print(arm, key, v["code"], flush=True)
                        return
                except Exception as exc:  # noqa: BLE001 - no provider payloads in logs
                    if i == 3:
                        print("failed", arm, key, type(exc).__name__, flush=True)
                    else:
                        await asyncio.sleep(2**i)

    for arm, rules, on in ARMS:
        with patch.object(calibrate, "OPEN", rules):
            if on:
                require(calibrate.OPEN == rules)
            await asyncio.gather(*(one(f, arm, rules, on) for f in cohort))


def report():
    return {
        calibrate.uid(f): {
            arm: load(HERE / arm / (calibrate.uid(f) + ".json"))["code"]
            for arm, _, _ in ARMS
        }
        for f, _, c, _ in calibrate.sample()
        if c
    }


if __name__ == "__main__":
    cohort = [f for f, _, c, _ in calibrate.sample() if c]
    asyncio.run(run())
