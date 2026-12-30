"""Single-pass writers. This module passes documents and settings, never questions."""

import asyncio
import json
import os
import sqlite3
import subprocess
import sys
import time
from contextlib import closing

from dreamlite import select
from exam import BINARY, HOME, POOL, digest, load, path, save, sha
from jarvis_connectors.dreamhost import lite
from jarvis_connectors.dreamhost.ledger import Project
from jarvis_connectors.dreamhost.sources import Material
from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client
from rules import BUDGET, folder, grid, name, waves
from seal import verify


def docs(s):
    with closing(sqlite3.connect(HOME / s / "corpus.db")) as db:
        yield from db.execute("SELECT * FROM docs ORDER BY id")


def scope(job):
    return ("eval", name(job))


def cli(root, *args, ark=False):
    env = {
        k: v
        for k, v in os.environ.items()
        if k
        in (
            "HOME",
            "PATH",
            "USER",
            "TMPDIR",
            "LANG",
            "HTTPS_PROXY",
            "HTTP_PROXY",
            "ALL_PROXY",
            "NO_PROXY",
            "CODEX_HOME",
        )
        or (ark and k == "ARK_API_KEY")
    }
    result = subprocess.run(
        [BINARY, "--connector", "dreaming", "--root", root, *map(str, args)],
        cwd=root,
        capture_output=True,
        env=env,
        timeout=1300,
        check=False,
    )
    data = json.loads(result.stdout or b"{}")
    if result.returncode:
        raise RuntimeError(data.get("error", "app"))
    return data


def params(root, key):
    return StdioServerParameters(
        command=str(BINARY),
        args=["--connector", "dreaming", "--root", str(root), "serve-mcp", key],
    )


def share(p, mode):
    v = p.version()
    return p.share(mode, (v.generation, v.head, v.epoch))


def coverage(s):
    keys = list(s.sources)
    spans = []
    for doc, parts in s.library.items():
        i = keys.index(str(parts[0].input_id)) + 1
        base = parts[0].source_spans[0][0]
        spans.extend([i, base + a, base + b] for a, b in s.coverage.spans.get(doc, []))
    return spans


async def inspect_project(p, expected):
    s = await p.snapshot()
    assert [digest([x.title, x.text]) for x in s.sources.values()] == expected
    spans = coverage(s)
    return dict(
        intervals=spans,
        covered=sum(b - a for _, a, b in spans),
        pages=len(s.pages),
        head=s.version.head,
        repair=len(s.metrics.get("repair", [])),
    )


async def packaged(job):
    root = folder(job)
    profile = job[1]
    flags = ["ark"] if profile != "A" else []
    if profile == "B-":
        flags.append("--no-thinking")
    assert cli(root, "selftest")["ok"]
    if profile == "A":
        flags = ["codex", "--account", cli(root, "ready")["pin"]]
    key = cli(root, "create", "Dock")["id"]
    p = Project(root, key)
    result = {"key": key, "waves": []}

    def show():
        return cli(root, "show", key)

    def permit(mode):
        v = show()
        return cli(
            root,
            "share",
            key,
            mode,
            "--expected",
            v["generation"],
            v["head"],
            v["epoch"],
        )

    def step(*files):
        ids = cli(root, "import", key, *[HOME / "inputs" / f for f in files])["ids"]
        start = time.monotonic()
        stats = cli(root, "study", key, *flags, "--conflicts", ark=profile != "A")
        stats["wall"] = time.monotonic() - start
        view = show()
        stats.update(pages=len(view["entries"]), pending=view["repair_sources"])
        result["waves"].append(stats)
        save(root / "timeline.json", result)
        return ids

    step("baseline.txt")
    first = show()
    new = step(
        "stock.xlsx",
        "contract.docx",
        "notice.eml",
        "notice.html",
        "rows.jsonl",
        "scan.pdf",
        "expire.txt",
    )
    previous = show()
    marker = "MUSHROOM8619547"
    permit("release")
    async with stdio_client(params(root, key)) as (r, w), ClientSession(r, w) as m:
        await m.initialize()
        tools = (await m.list_tools()).tools
        result["readonly"] = len(tools) == 7 and all(
            t.annotations.readOnlyHint for t in tools
        )
        result["before"] = marker in str(
            (await m.call_tool("pull", {"ids": [], "terms": [marker]})).content
        )
        permit("private")
        result["unshared"] = (await m.call_tool("context", {})).isError
    permit("release")
    async with stdio_client(params(root, key)) as (r, w), ClientSession(r, w) as m:
        await m.initialize()
        assert not (await m.call_tool("context", {})).isError
        cli(root, "revoke", key, new[-1], 1)
        result["expired"] = (
            await m.call_tool("pull", {"ids": [], "terms": [marker]})
        ).isError
    rolled = show()
    result.update(
        removed_pages=len(previous["entries"]) - len(rolled["entries"]),
        independent=rolled["entries"] == first["entries"],
        queued=rolled["repair_sources"],
        private=rolled["sharing"] == "private",
    )

    def clean():
        return all(
            marker.encode(enc) not in fp.read_bytes()
            for fp in root.glob(key + ".sqlite3*")
            for enc in ("utf8", "utf-16le", "utf-16be")
        )

    result["clean"] = clean()
    step("amend.md")
    last = show()
    result["clean_after"] = clean()
    result["stale_day_visible"] = any(
        "四月十二日" in e["body"] and "五月十九日" not in e["body"]
        for e in last["entries"]
    )
    result["new_day_visible"] = any(
        "五月十九日" in e["body"] or "5月19" in e["body"] for e in last["entries"]
    )
    result["restored_sources"] = sum(x["covered"] > 0 for x in last["sources"][1:7])
    result["visual"] = next(
        x["missing"] for x in last["sources"] if x["title"] == "scan.pdf"
    )
    result["receipts"] = all(
        bool(cli(root, "evidence", key, e["evidence"][0]["id"], last["epoch"])["text"])
        for e in last["entries"]
        if e["evidence"]
    )
    result["regrant"] = permit("release")["shared"]
    result.update(await inspect_project(p, load(HOME / "bundle/docs.json")["paths"]))
    save(root / "wave1.json", result)


async def host(job):
    s, track, _, arm = job
    root = folder(job)
    p = Project.create(root, s)
    (root / "key").write_text(p.id)
    data = load(HOME / s / "docs.json")
    before = time.monotonic()
    if "inventory" in data:
        p.ingest([POOL / path(i) for i in data["inventory"]])
    else:
        p.add(
            p.version(),
            (
                (str(n - 1), Material(title, t, ((0, "UTF-8"),), sha(t)))
                for n, title, t in docs(s)
            ),
        )
    await inspect_project(p, data["paths"])
    ingest = time.monotonic() - before
    for w in waves(job):
        progress = []

        def observe(e):
            progress.append(e)
            save(root / "progress.json", progress)

        start = time.monotonic()
        stats = await lite.study(
            p,
            "codex" if track == "A" else "ark",
            thinking=track != "B-",
            conflicts=arm == "conflict",
            progress=observe,
        )
        wall = time.monotonic() - start
        meta = await inspect_project(p, data["paths"])
        snapshot = root / str(w)
        snapshot.mkdir()
        target = Project(snapshot, p.id)
        with p.connection() as src, closing(sqlite3.connect(target.path)) as dest:
            src.backup(dest)
        share(target, "release")
        save(
            root / f"wave{w}.json",
            dict(
                key=p.id,
                ingest_s=ingest,
                wall=wall,
                stats=stats,
                events=progress,
                **meta,
            ),
        )


async def native(job):
    s, track, _, _ = job
    root = folder(job)
    player = select(track, scope(job))
    start = time.monotonic()
    async with asyncio.timeout(BUDGET["seconds"]):
        stats = await player.write(root / "store.sqlite", docs(s), BUDGET.copy())
    wall = time.monotonic() - start
    save(
        root / "wave1.json",
        dict(
            stats=stats,
            intervals=stats["intervals"],
            wall=wall,
            pages=len(player.published(root / "store.sqlite")),
        ),
    )


def run(job):
    root = folder(job)
    root.mkdir(parents=True, exist_ok=False)
    start = time.monotonic()
    try:
        asyncio.run({"native": native, "host": host, "zip": packaged}[job[2]](job))
        save(root / "end.json", dict(status="done", elapsed=time.monotonic() - start))
    except Exception as e:
        import traceback

        (root / "error.txt").write_text(traceback.format_exc())
        save(
            root / "end.json",
            dict(status=type(e).__name__, elapsed=time.monotonic() - start),
        )
        raise


async def pipeline():
    jobs = grid()
    a = asyncio.Semaphore(2)
    b = asyncio.Semaphore(3)
    big = asyncio.Semaphore(1)

    async def launch(job):
        if (folder(job) / "end.json").exists():
            return
        async with a if job[1] == "A" else b:
            heavy = job[2] == "host" and job[0] in ("tier", "energy")
            if heavy:
                await big.acquire()
            try:
                print(time.strftime("%H:%M:%S"), "start", name(job), flush=True)
                with (HOME / (name(job) + ".log")).open("ab") as fp:
                    proc = await asyncio.create_subprocess_exec(
                        sys.executable, __file__, name(job), stdout=fp, stderr=fp
                    )
                    rc = await proc.wait()
                print(time.strftime("%H:%M:%S"), "finish", name(job), rc, flush=True)
            finally:
                if heavy:
                    big.release()

    await asyncio.gather(*(launch(j) for j in jobs))


if __name__ == "__main__":
    print(verify(), flush=True)
    if len(sys.argv) == 1:
        asyncio.run(pipeline())
    else:
        run(next(j for j in grid() if name(j) == sys.argv[1]))
