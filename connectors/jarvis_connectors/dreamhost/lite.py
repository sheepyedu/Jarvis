"""DreamLite desktop adapter. One durable authority, no staging files or background sends."""

from __future__ import annotations

import asyncio
import hashlib
import json
import os
import time
from collections import defaultdict
from contextlib import closing
from dataclasses import replace
from uuid import uuid4

from dreaming import Notebook, StorageConflictError
from dreaming.agent.coverage import Coverage
from dreaming.agent.notes import Reference
from dreaming.agent.runtime import ResearchError
from dreaming.wiki.pipeline import WikiChange, WikiChanges, WikiPage
from dreamlite import select
from dreamlite.engine import Reader
from dreamlite.store import Store, pack, require

from .service import DEFAULT_PROVIDER, MODELS

ENGINE = "DreamLite R3.1"


class AccountChanged(Exception):
    """Abort all waves immediately rather than retrying an account mismatch."""


def restore(store, state):
    """Translate persistent source IDs to a fresh scoped store, checking every receipt."""
    keys = dict(enumerate(state.sources, 1))
    ids = {key: n for n, key in keys.items()}
    store.import_all(
        (n, ("[历史口径] " if key in state.superseded else "") + src.title, src.text)
        for n, key in keys.items()
        for src in [state.sources[key]]
    )
    pages = {str(p.wiki_id): p for p in state.pages}
    prior = {}
    for page_id, meta in state.metrics.get("lite", {}).items():
        page = pages[page_id]
        view = store.view()
        for key in meta["deps"]:
            view.fetch(ids[key], 0, 1)
        refs = []
        for key, a, b in meta["spans"]:
            require(key in meta["deps"])
            refs.append(view.fetch(ids[key], a, b)["id"])
        view.commit_batch(
            page_id, [{"title": page.title, "text": page.body, "sources": refs}]
        )
        prior[
            "M" + str(store.db.execute("SELECT last_insert_rowid()").fetchone()[0])
        ] = page
    return ids, keys, prior


def native_reader(state):
    """Hydrate only the pinned release. Never consult the current private head."""
    store = Store(None, (state.version.project, state.scope.user_id), True)
    try:
        _, keys, prior = restore(store, state)
        items = list(store.context().values())
        for item in items:
            item["page"] = str(prior[item["id"]].wiki_id)
            item["historical"] = any(
                keys[n] in state.superseded for n, _, _ in item["spans"]
            )
        return Reader(store.view(), items)
    except BaseException:
        store.close()
        raise


async def project_delta(store, state, keys, prior, stats):
    """Project validated spans onto the same immutable chunks as preview, Wiki and MCP."""
    vault = state.vault()
    parts = defaultdict(list)
    for n, doc in vault.docs.items():
        first = doc.chunks[0]
        start = first.source_spans[0][0]
        parts[str(first.input_id)].append((n, doc, start, start + len(doc.text)))

    def overlap(key, a, b):
        require(0 <= a < b <= len(state.sources[key].text))
        for n, doc, start, end in parts[key]:
            if start < b and end > a:
                yield n, doc, max(a, start) - start, min(end, b) - max(a, start)

    coverage = Coverage()
    before = sum(state.covered(doc) for doc in state.library)
    for n, a, b in stats["intervals"]:
        for number, doc, start, size in overlap(keys[n], a, b):
            coverage.add(f"doc:{number}", start, size)
            state.coverage.add(doc.id, start, size)
    gain = sum(state.covered(doc) for doc in state.library) - before
    memory = store.context()
    changes, meta = [], {}
    for mid, page in prior.items():
        if mid in memory:
            key = str(page.wiki_id)
            meta[key] = state.metrics["lite"][key]
        else:
            changes.append(
                WikiChange(
                    page.version,
                    replace(page, version=page.version + 1),
                    True,
                    "superseded",
                )
            )
    chunks = state.chunks
    last = max((p.page_id for p in state.pages), default=0)
    known = {(p.title, p.body, p.citations) for p in prior.values()}
    for row in store.active():
        mid = "M" + str(row["id"])
        if mid in prior:
            continue
        item = memory[mid]
        deps = [keys[n] for n in json.loads(row["dependencies"])]
        spans = [[keys[n], a, b] for n, a, b in item["spans"]]
        documents, cited = {}, {}
        for key, a, b in spans:
            require(key in deps)
            for number, doc, start, size in overlap(key, a, b):
                documents[doc.id] = number
                for chunk in doc.intersect(start, size):
                    cited[chunk] = Reference(
                        "chunk", chunk, str(chunks[chunk].revision)
                    )
        require(cited)
        signature = (item["title"], item["text"], tuple(cited.values()))
        if signature in known and not stats["replacements"]:
            continue
        known.add(signature)
        last += 1
        page = WikiPage(
            state.scope,
            uuid4(),
            1,
            last,
            item["title"],
            item["text"],
            "memory",
            tuple(documents.items()),
            (),
            signature[-1],
        )
        meta[str(page.wiki_id)] = {"deps": deps, "spans": spans}
        changes.append(WikiChange(0, page))
    evidence = {
        r.key: chunks[r.key] for change in changes for r in change.page.citations
    }
    notebook = await Notebook.load(state.store, state.scope)
    return (
        WikiChanges(tuple(changes), notebook, tuple(evidence.values()), coverage),
        meta,
        gain,
    )


async def study(
    project,
    provider=DEFAULT_PROVIDER,
    *,
    expected=None,
    focus=None,
    calls=48,
    progress=None,
    account=None,
    conflicts=False,
    thinking=True,
    effort="medium",
    fixture=None,
):
    if provider not in MODELS or not 1 <= calls <= 48:
        raise ValueError("Invalid provider or request limit")
    if provider == "ark" and not fixture and not os.getenv("ARK_API_KEY", "").strip():
        raise ResearchError("ark_key")
    state = await project.snapshot()
    version = state.version
    if expected is not None and tuple(expected) != (version.generation, version.head):
        raise StorageConflictError("Refresh project")
    if (
        not state.sources
        or focus is not None
        and (not focus or not set(focus) <= state.library.keys())
    ):
        raise ValueError("Invalid study scope")

    start = time.monotonic()
    track = select(
        "A" if provider == "codex" else "B+" if thinking else "B-",
        (version.project, state.scope.user_id),
    )
    backend = track.backend
    if effort not in ("medium", "high"):
        raise ValueError("Invalid effort")
    if provider == "codex":
        backend.write_effort = effort
    else:
        effort = "high" if thinking else "disabled"
    backend.guard = lambda: project.check(version)
    if provider == "codex":

        def bind(owner):
            if account and hashlib.sha256(pack(owner).encode()).hexdigest() != account:
                raise AccountChanged

        backend.bind_owner = bind
    else:
        backend.plan_effort = "high"
    complete = fixture or backend.complete
    attempts = 0

    def report(**event):
        if progress:
            progress(
                {
                    "ms": round(1000 * (time.monotonic() - start)),
                    "context": attempts,
                    **event,
                }
            )

    async def dispatch(role, instructions, data):
        nonlocal attempts
        project.check(version)
        attempts += 1
        report(tool=role)
        if conflicts and role in ("write", "follow"):
            instructions += " 核对主体、期间、版本、单位、合并范围和更正依据，分别列出不一致与未核实之处。"
        result = await complete(role, instructions, data)
        project.check(version)
        return result

    backend.complete = dispatch
    report(stage="DreamLite", limit=calls)
    with closing(track.connect(None, track.scope, True)) as store:
        ids, keys, prior = restore(store, state)
        pending = set(state.metrics.get("repair", []))
        with store.transaction() as db:
            db.executemany(
                "INSERT INTO repair VALUES (?)", [(ids[k],) for k in pending]
            )
        revisit = {n for key, n in ids.items() if key not in state.published}
        priority = []
        for doc in dict.fromkeys(focus or ()):
            segments = state.library[doc]
            n = ids[str(segments[0].input_id)]
            a, b = segments[0].source_spans[0][0], segments[-1].source_spans[0][1]
            priority.append((n, (a + b) // 2))
            revisit.add(n)
        if "lite" not in state.metrics or not (pending or revisit):
            revisit = set(keys)
        budget = {
            "calls": calls,
            "reads": 355000,
            "pure": 24000,
            "priority": priority,
            "revisit": revisit,
        }
        job = asyncio.create_task(track.write(store, (), budget))
        try:
            async with asyncio.timeout(1200):
                while not job.done():
                    await asyncio.wait({job}, timeout=0.2)
                    project.check(version)
                stats = job.result()
        except AccountChanged:
            raise ResearchError("account_changed") from None
        finally:
            job.cancel()
            await asyncio.gather(job, return_exceptions=True)
        if not stats["nonempty"]:
            status = next(
                (e["http"] for e in reversed(track.events) if "http" in e), None
            )
            if status == 401:
                raise ResearchError("ark_key")
            if status == 429:
                raise ResearchError("quota")
            raise ResearchError(
                "provider_failed" if stats["status"] == "partial" else "no_memory"
            )
        delta, meta, gain = await project_delta(store, state, keys, prior, stats)
        repair = [keys[r[0]] for r in store.db.execute("SELECT source FROM repair")]

    metrics = {
        "engine": ENGINE,
        "model": MODELS[provider],
        "provider": provider,
        "effort": effort,
        "status": stats["status"],
        "calls": len(stats["sends"]),
        "gain": gain,
        "elapsed_ms": round(1000 * (time.monotonic() - start)),
        "charged": stats["charged"],
        "waves": stats["waves"],
        "edits": len(delta.pages),
        "tokens": sum(
            e.get(k, 0) for e in track.events for k in ("cached", "uncached", "output")
        ),
    }
    head = await project.publish(
        state, delta, {**metrics, "lite": meta, "repair": repair}
    )
    return dict(head=head, **metrics)
