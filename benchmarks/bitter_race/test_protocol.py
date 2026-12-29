"""Synthetic regressions for the sealed scorer and the public project interface."""

import asyncio
import json
from contextlib import closing
from dataclasses import replace

import pytest
from dreaming import StorageConflictError
from jarvis_connectors.dreamhost.foreground import publication
from jarvis_connectors.dreamhost.ledger import Project
from jarvis_connectors.dreamhost.service import Reader
from protocol import citations, deterministic, needle_hits, verdict
from run import metrics


def test_verdict_and_identifier_exclusion():
    valid = {"fatal": False, "reason": "partial", "score": 0.5}
    assert verdict(json.dumps(valid)) == valid
    for update in (
        {"score": 1.1},
        {"score": True},
        {"fatal": True},
        {"fatal": 0},
        {"score": float("nan")},
    ):
        with pytest.raises(ValueError):
            verdict(json.dumps({**valid, **update}))
    assert deterministic("only [[8472]]", {"atoms": ["8472"]}) == 0


def test_links_require_shown_id_and_real_coordinates():
    packets = [{"items": [{"id": "alpha", "text": "A"}]}]
    sources = {"alpha": [("p", 0, 19)], "hidden": [("q", 3, 4)]}
    trace = citations("[[alpha]][[hidden]][[other]]", packets, sources)
    assert trace == {"valid": 1, "total": 3, "grounded": False}
    memory = [{"id": "alpha", "text": "one two"}]
    needles = [
        {"evidence": ["p", 0, 19, "x"], "atoms": ["one", "two"]},
        {"evidence": ["p", 17, 22, "x"], "atoms": ["one", "two"]},
        {"evidence": ["q", 3, 4, "x"], "atoms": ["one", "two"]},
        {"evidence": ["p", 0, 19, "x"], "atoms": ["one", "three"]},
    ]
    assert needle_hits(memory, sources, needles) == [True, False, False, False]


def test_context_counters_are_cumulative_only_within_a_thread():
    first = {"input": 15, "tokens": 18, "cached": 4}
    second = {"input": 50, "tokens": 56, "cached": 16}
    events = [
        {"provider": "openai"},
        first,
        first,
        second,
        {"provider": "openai"},
        first,
    ]
    result = metrics(events)
    assert (result["rounds"], result["tokens"], result["cached"]) == (3, 74, 20)
    ark = [{"billed": 24, "prompt": 20, "cache": 8}, first]
    assert metrics(ark)["tokens"] == 24


def test_scope_receipts_revocation_and_replacement(tmp_path):
    async def check():
        owner, other = (Project.create(tmp_path, name) for name in ("owner", "other"))
        file = tmp_path / "sample.md"
        file.write_text("bronze-marker")
        (key,) = owner.ingest([file])
        file.write_text("ivory-marker")
        other.ingest([file])
        state = await owner.snapshot()
        with pytest.raises((ValueError, PermissionError, StorageConflictError)):
            await publication(other, state)
        with (
            closing(Reader(owner, state)) as a,
            closing(Reader(other, await other.snapshot())) as b,
        ):
            hit = (await a.call("search_raw", query="bronze"))["items"][0]
            handle = hit["evidence"][0]
            assert (await a.call("read_evidence", handle=handle))[
                "text"
            ] == "bronze-marker"
            assert not (await b.call("search_raw", query="bronze"))["items"]
            with pytest.raises(ValueError):
                await b.call("read_evidence", handle=handle)
            with pytest.raises(ValueError):
                await a.call("read_evidence", handle=handle + "1")
            chunk = state.chunks[hit["id"]]
            with pytest.raises(ValueError):
                replace(chunk, source_spans=((0, 999),)).verify_original(
                    "bronze-marker"
                )
            owner.revoke(key, 1)
            with pytest.raises(StorageConflictError):
                await a.call("read_evidence", handle=handle)
            with pytest.raises(StorageConflictError):
                await publication(owner, state)
        owner.ingest([file])
        with closing(Reader(owner, await owner.snapshot())) as new:
            assert not (await new.call("search_raw", query="bronze"))["items"]
            assert (await new.call("search_raw", query="ivory"))["items"]

    asyncio.run(check())
