"""Tier 1 reference driver. Raw answers, traces, errors and verdicts stay private."""

import argparse
import asyncio
import os
import shutil
import sys
import tempfile
import time
from contextlib import closing

from corpus import CACHE, HERE, dump, load, sha
from dreaming.agent.bridge import pack
from dreaming.agent.runtime import ResearchError
from freeze import SIZES, template, verify
from jarvis_connectors.dreamhost.foreground import configure, hybrid, publication
from jarvis_connectors.dreamhost.ledger import Project
from jarvis_connectors.dreamhost.service import Reader, study
from lifecycle import lifecycle
from protocol import citations, deterministic, judge, needle_hits, provenance

LIMIT = 1200
MODELS = {"A": "codex", "B": "ark"}
JUDGES = {"Astra": "codex", "DS": "ark"}


def metrics(events):
    ark = [e for e in events if "billed" in e]
    tools = [e for e in events if "tool" in e]
    counts = {"tools": len(tools), "tool_errors": sum(not e["ok"] for e in tools)}
    if ark:
        return dict(
            counts,
            rounds=len(ark),
            tokens=sum(e["billed"] for e in ark),
            input=sum(e["prompt"] for e in ark),
            cached=None
            if any(e["cache"] is None for e in ark)
            else sum(e["cache"] for e in ark),
        )
    rounds, heads, session = 0, {}, 0
    for e in events:
        if "provider" in e:
            session += 1
        if "tokens" in e and "cached" in e:
            if e["tokens"] > heads.get(session, {}).get("tokens", 0):
                rounds += 1
            heads[session] = e
    return dict(
        counts,
        rounds=rounds,
        **{k: sum(v[k] for v in heads.values()) for k in ("tokens", "input", "cached")},
    )


def elapsed(start):
    return round(time.monotonic() - start, 3)


def reason(exc):
    if isinstance(exc, TimeoutError):
        return "wall_limit"
    if str(exc) in (
        "No Wiki pages created",
        "Missing research agenda",
        "Incomplete Codex tool transcript",
        "model_mismatch",
        "unsafe_config",
        "model_access",
        "login_required",
        "context_limit",
        "transport",
        "quota",
    ):
        return str(exc)
    if isinstance(exc, ResearchError):
        return "provider_error"
    return type(exc).__name__


async def write(root, provider, name):
    path = template(name)
    private = root / "project"
    private.mkdir()
    shutil.copyfile(path, private / path.name)
    project = Project(private, path.stem)
    events = []
    start = time.monotonic()
    status = "published"
    with (root / "events.jsonl").open("x") as stream:

        def observe(row):
            events.append(row)
            print(pack(row), file=stream, flush=True)

        try:
            async with asyncio.timeout(LIMIT):
                await study(project, provider, configure=configure, progress=observe)
        except Exception as exc:  # noqa: BLE001 - closed failure categories
            status = reason(exc)
    result = dict(
        status=status,
        seconds=elapsed(start),
        **metrics(events),
        contexts=sum("provider" in e for e in events),
        limits=sum(e.get("reason") == "limit" for e in events),
        roles=[e["role"] for e in events if "role" in e],
    )
    state = await project.snapshot()
    assert bool(state.version.head) == (status == "published")
    memory = await publication(project, state)
    spans, resolve = provenance(state, load(path.parent / "ids.json"))
    for page in state.pages:
        spans[str(page.wiki_id)] = resolve(page.citations)
    for key, note in (await state.store.load_notes(state.scope)).items():
        spans[key] = resolve(note.sources)
    assert all(spans.get(m["id"]) for m in memory)
    result.update(
        needles=needle_hits(memory, spans, load(CACHE / "needles.json")),
        pages=len(state.pages),
        entries=len(memory),
        chars=sum(len(m["text"]) for m in memory),
    )
    dump(root / "memory.json", memory)
    dump(root / "spans.json", spans)
    dump(root / "write.json", result)
    print(provider, name, "write", result, flush=True)


async def pure(provider, question, memory):
    env = {
        k: os.environ[k]
        for k in (
            "PATH",
            "HOME",
            "LANG",
            "USER",
            "TMPDIR",
            "CODEX_HOME",
            "ALL_PROXY",
            "HTTP_PROXY",
            "HTTPS_PROXY",
        )
        if k in os.environ
    }
    env["PYTHONPATH"] = os.pathsep.join(
        str(HERE.parents[1] / p) for p in ("memorax-dreaming/src", "connectors")
    )
    if provider == "ark":
        env.update(
            {k: os.environ[k] for k in ("ARK_API_KEY", "ARK_BASE_URL", "ARK_MODEL")}
        )
    with tempfile.TemporaryDirectory() as work:
        proc = await asyncio.create_subprocess_exec(
            sys.executable,
            "-m",
            "jarvis_connectors.dreamhost.foreground",
            stdin=asyncio.subprocess.PIPE,
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.DEVNULL,
            cwd=work,
            env=env,
        )
        try:
            payload = pack(
                {"provider": provider, "question": question, "memory": memory}
            )
            output, _ = await proc.communicate(payload.encode())
            if proc.returncode:
                raise RuntimeError("Detached process failed")
            import json

            return json.loads(output)
        finally:
            if proc.returncode is None:
                proc.kill()
                await proc.wait()


def questions(name):
    return load(CACHE / ("special.json" if name == "S5_S6" else "pool.json"))


async def read(root, provider, name, mode):
    path = template(name)
    project = Project(root / "project", path.stem)
    state = await project.snapshot()
    memory = await publication(project, state)
    assert memory == load(root / "memory.json")
    sources = load(root / "spans.json")
    if mode == "pure" and not memory:
        print(provider, name, "pure unavailable (empty publication)", flush=True)
        return
    dest = root / mode
    dest.mkdir(exist_ok=True)
    with (
        closing(Reader(project, state))
        if mode == "hybrid"
        else tempfile.TemporaryDirectory() as reader
    ):
        for i, q in enumerate(questions(name)):
            target = dest / f"{i:02}.json"
            if target.exists():
                continue
            events = []
            started = time.monotonic()
            project.check(state.version)
            if mode == "hybrid":
                answer, packets = await hybrid(
                    provider, reader, q["question"], events.append
                )
            else:
                result = await pure(provider, q["question"], memory)
                answer, packets, events = (
                    result["answer"],
                    [{"items": memory}],
                    result["events"],
                )
            project.check(state.version)
            trace = citations(answer, packets, sources)
            row = dict(
                seconds=elapsed(started),
                answer=answer,
                events=events,
                **metrics(events),
                score=deterministic(answer, q),
                trace=trace,
            )
            dump(target, row)
            if mode == "hybrid":
                dump(dest / f"{i:02}.packets", packets)
            print(provider, name, mode, i, row["tokens"], flush=True)


async def evaluate(root, name, mode, referee):
    path = root / mode
    dest = path / referee
    if mode == "pure" and not load(root / "memory.json"):
        return
    dest.mkdir(exist_ok=True)
    for i, q in enumerate(questions(name)):
        source = path / f"{i:02}.json"
        target = dest / source.name
        if target.exists():
            assert load(target)["response_sha"] == sha(source.read_bytes())
            continue
        events = []
        row = load(source)
        started = time.monotonic()
        result = await judge(
            JUDGES[referee], q, row["answer"], row["trace"], events.append
        )
        dump(
            target,
            dict(
                **result,
                response_sha=sha(source.read_bytes()),
                seconds=elapsed(started),
                **metrics(events),
            ),
        )
        print(root.parent.name, name, mode, referee, i, flush=True)


async def run(args):
    os.umask(0o077)
    provider = MODELS[args.track]
    root = CACHE / "r00" / args.track / args.name
    root.mkdir(parents=True, exist_ok=True)
    if args.name == "life":
        verify()
        events = []
        start = time.monotonic()
        assert not (root / "life.json").exists()
        result = await lifecycle(provider, events.append)
        result.update(seconds=elapsed(start), **metrics(events))
        dump(root / "events.json", events)
        dump(root / "life.json", result)
        print(provider, result, flush=True)
        return
    verify(args.name)
    if args.stage in ("all", "write"):
        await write(root, provider, args.name)
    for mode in ("hybrid", "pure"):
        if args.stage in ("all", mode):
            await read(root, provider, args.name, mode)
        if args.stage in ("all", *JUDGES):
            for referee in JUDGES:
                if args.stage in ("all", referee):
                    await evaluate(root, args.name, mode, referee)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("track", choices=MODELS)
    parser.add_argument("name", choices=[*SIZES, "life"])
    parser.add_argument(
        "stage",
        choices=["all", "write", "hybrid", "pure", *JUDGES],
        default="all",
        nargs="?",
    )
    asyncio.run(run(parser.parse_args()))
