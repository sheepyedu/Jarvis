"""Paid live evaluation on selected public news clippings. Never save text or responses."""

import argparse
import asyncio
import json
import tempfile
import time
from contextlib import closing
from pathlib import Path

from dreaming import StorageConflictError

from jarvis_connectors.dreamhost.ledger import Project
from jarvis_connectors.dreamhost.service import Reader, study
from jarvis_connectors.dreamhost.sources import digest

# Zero-based article ordinals in the original concatenated markdown files.
SAMPLES = [("13f06208", 40), ("83e392e9", 1), ("0ddad8c6", 171), ("42980653", 179)]
PROBES = [
    ("issue", "中国电信发行市盈率及网上发行中签率", [(0, "16.37"), (0, "0.95629301%")]),
    ("close", "中国电信上市首日收盘价和涨幅", [(1, "6.11"), (1, "34.88%")]),
    (
        "revenue",
        "中国电信2021年上半年经营收入和营收口径是否一致",
        [(2, "2175.47"), (3, "2192")],
    ),
    ("plan", "控股股东增持金额下限和计划期限", [(3, "40亿元"), (3, "十二个月")]),
]


def prepare(pool, root):
    paths, selected = [], []
    for stem, n in SAMPLES:
        (p,) = pool.rglob("clip_" + stem + ".md")
        raw = p.read_text(encoding="utf8")
        text = raw.split("\n\n---\n\n")[n]
        path = root / (stem + ".md")
        path.write_text(text, encoding="utf8")
        paths.append(path)
        a = raw.index(text)
        selected.append(
            {
                "source": p.name,
                "article": n,
                "start": a,
                "end": a + len(text),
                "sha256": digest(text.encode()),
            }
        )
    return paths, selected


async def score(project, ids):
    s = await project.snapshot(pinned=True)
    position = {k: i for i, k in enumerate(ids)}
    out = {
        "pages": len(s.pages),
        "notes": len(await s.store.load_notes(s.scope)),
        "chars": sum(len(m.text) for m in s.sources.values()),
        "covered": sum(s.covered(d) for d in s.library),
    }
    chunks = s.chunks
    out["wiki"] = [
        {
            "number": p.page_id,
            "version": p.version,
            "kind": p.page_type,
            "chars": len(p.body),
            "citations": [position[str(chunks[r.key].input_id)] for r in p.citations],
        }
        for p in s.pages
    ]
    out["probes"] = {}
    with closing(await Reader.open(project)) as reader:
        for slug, q, gold in PROBES:
            if any(i >= len(ids) for i, _ in gold):
                continue
            packet = await reader.call("build_context", query=q, budget=8000, limit=8)
            handles = {}
            for item in packet["items"]:
                for handle in item.get("evidence", []):
                    if handle in handles:
                        continue
                    page = await reader.call("read_evidence", handle=handle)
                    # Every selected article fits one chunk. Reject ambiguous duplicates.
                    matches = [
                        i
                        for i, k in enumerate(ids)
                        if page["text"] == s.sources[k].text
                        and page["version"] == str(s.manifest[k])
                    ]
                    assert len(matches) == 1 and page["next_offset"] is None
                    handles[handle] = matches[0]
            spans = []
            for i, word in gold:
                a = s.sources[ids[i]].text.index(word)
                spans.append([i, a, a + len(word)])
            out["probes"][slug] = {
                "gold": spans,
                "expanded": sorted(set(handles.values())),
                "handles": len(handles),
                "hit": all(i in handles.values() for i, _ in gold),
                "same_page": any(
                    all(word in p.body for _, word in gold) for p in s.pages
                ),
                "layers": [it["kind"] for it in packet["items"]],
            }
    return out


async def run(pool, root, provider, out):
    paths, samples = prepare(pool, root)
    result = {"provider": provider, "samples": samples, "runs": {}}

    def save():
        out.write_text(
            json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf8"
        )

    async def measure(name, project, ids):
        print(name, "start", flush=True)
        data = await study(project, provider)
        result["runs"][name] = data
        data.update(await score(project, ids))
        save()
        print(name, data["elapsed_ms"], data["pages"], flush=True)

    p = Project.create(root, "incremental")
    ids = p.ingest(paths[:3])
    await measure("initial", p, ids)
    with closing(await Reader.open(p)) as older:
        new = p.ingest(paths[3:])
        await measure("incremental", p, ids + new)
        assert not any(
            "2192" in x["text"]
            for x in (await older.call("search_raw", query="2192"))["items"]
        )
        with closing(await Reader.open(p)) as current:
            hits = await current.call("search_raw", query="2192")
            h = next(x["evidence"][0] for x in hits["items"] if "2192" in x["text"])
            assert "2192" in (await current.call("read_evidence", handle=h))["text"]
            start = time.monotonic()
            version = p.revoke(new[0], 1)
            result["rollback_ms"] = round((time.monotonic() - start) * 1000, 2)
            for reader in [current, older]:
                try:
                    await reader.call("read_evidence", handle=h)
                except StorageConflictError:
                    continue
                raise AssertionError("old grant accepted")
            assert version.head == 1
            restored = await score(p, ids)
            assert restored["wiki"] == result["runs"]["initial"]["wiki"]
            result["rollback"] = {
                "head": version.head,
                "epoch": version.epoch,
                "sessions_rejected": 2,
                "restored": restored,
            }
            save()
    p = Project.create(root, "fresh")
    await measure("fresh", p, p.ingest(paths))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("provider", choices=("ark", "codex"))
    parser.add_argument("pool", type=Path)
    parser.add_argument("out", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as root:
        asyncio.run(run(args.pool, Path(root), args.provider, args.out))
