"""Desktop DreamLite integration. Only synthetic projects, no live model calls."""

import asyncio
import json
import secrets
from contextlib import closing

import httpx
import pytest
from dreaming import StorageConflictError
from dreaming.agent.runtime import ResearchError
from dreamlite.ark import Ark
from dreamlite.astra import Astra
from jarvis_connectors.dreamhost import lite
from jarvis_connectors.dreamhost.__main__ import main, show
from jarvis_connectors.dreamhost.ledger import Project, ReplacementRequired
from jarvis_connectors.dreamhost.service import Reader, server
from jarvis_connectors.dreamhost.sources import Material

pytestmark = pytest.mark.asyncio


def add(p, *texts):
    return p.add(
        p.version(),
        [
            (secrets.token_hex(12), Material(f"doc{i}.txt", s, ((0, "p1"),), "test"))
            for i, s in enumerate(texts)
        ],
    )


def grant(p, mode):
    v = p.version()
    p.share(mode, (v.generation, v.head, v.share_epoch))


async def fixture(role, instructions, data):
    if role == "plan":
        return json.dumps([int(s.split("|")[0]) for s in data["list"].splitlines()])
    if role == "reconcile":
        return "[]"
    return json.dumps(
        {
            "notes": [
                {"title": "summary", "text": item["text"], "sources": [item["id"]]}
                for item in data["passages"]
            ]
        }
    )


def scrub(p, marker):
    for path in p.path.parent.glob(p.path.name + "*"):
        for encoding in ("utf-8", "utf-16le", "utf-16be"):
            assert marker.encode(encoding) not in path.read_bytes()


async def test_unshared_changes_and_lite_recovery(tmp_path):
    p = Project.create(tmp_path, "Research")
    marker = secrets.token_hex(26)
    docs = [marker, *[f"example {i}" for i in range(8)]]
    sources = add(p, *docs)
    data = await lite.study(p, fixture=fixture)
    assert data["model"] == "gpt-6.3-astra" and data["waves"] == 2
    grant(p, "release")
    first = await show(p)
    assert len(first["entries"]) == 9
    assert all(r["covered"] == r["chars"] for r in first["sources"])
    with closing(await Reader.open(p, external=True)) as reader:
        tools = await server(reader).list_tools()
        assert len(tools) == 7 and all(t.annotations.readOnlyHint for t in tools)
        ctx = await reader.call("context")
        mid = next(item["id"] for item in ctx["items"] if item["text"] == marker)
        assert (await reader.call("pull", ids=[mid], terms=[]))["items"][0][
            "text"
        ] == marker
        assert (await reader.call("search_raw", query=marker))["items"]
        add(p, "outside share")
        assert not (await reader.call("pull", ids=[], terms=["outside share"]))["items"]
        grant(p, "private")
        with pytest.raises(StorageConflictError):
            await reader.call("context")
    grant(p, "raw")
    with closing(await Reader.open(p, external=True)) as raw:
        assert len(await server(raw).list_tools()) == 5
        with pytest.raises(ValueError):
            await raw.call("context")
    grant(p, "release")
    with closing(await Reader.open(p, external=True)) as old:
        p.revoke(sources[0], 1)
        with pytest.raises(StorageConflictError):
            await old.call("pull", ids=[], terms=[marker])
    scrub(p, marker)
    with pytest.raises(PermissionError):
        await Reader.open(p, external=True)
    repaired = await show(p)
    assert repaired["sharing"] == "private" and repaired["status"] == "recovered"
    assert repaired["repair_sources"] == 6
    assert {s["id"] for s in repaired["sources"] if s["covered"]} == set(sources[-2:])
    assert {r["body"] for r in repaired["entries"]} == set(docs[-2:])
    assert marker not in str(repaired)
    await lite.study(p, fixture=fixture)
    after = await show(p)
    assert after["repair_sources"] == 0
    assert {r["body"] for r in after["entries"]} == set(docs[1:]) | {"outside share"}
    scrub(p, marker)


@pytest.mark.parametrize("mode", ["private", "revoke", "replace", "add"])
async def test_inflight(tmp_path, mode):
    p = Project.create(tmp_path, "Test")
    path = tmp_path / "draft.txt"
    marker = secrets.token_hex(18)
    path.write_text(marker)
    (key,) = p.ingest([path])
    grant(p, "raw")
    entered, resume = asyncio.Event(), asyncio.Event()

    async def pending(*args):
        entered.set()
        await resume.wait()
        return await fixture(*args)

    job = asyncio.create_task(lite.study(p, fixture=pending))
    await asyncio.wait_for(entered.wait(), 3)
    if mode == "private":
        grant(p, mode)
    elif mode == "revoke":
        p.revoke(key, 1)
    elif mode == "add":
        add(p, "new")
    else:
        path.write_text("changed")
        with pytest.raises(ReplacementRequired) as error:
            p.ingest([path])
        p.ingest(
            [path], choice="replace", confirmation=error.value.impact["confirmation"]
        )
    resume.set()
    if mode == "private":
        assert (await job)["head"] and p.shared()[0] == "private"
    else:
        with pytest.raises(StorageConflictError):
            await job
        assert p.version().head == 0
        if mode != "add":
            scrub(p, marker)


@pytest.mark.parametrize("thinking", [True, False])
async def test_ark_native_without_codex(tmp_path, monkeypatch, thinking):
    p = Project.create(tmp_path, "Test")
    add(p, *[f"report {n}" for n in range(8)])
    secret = secrets.token_hex(28)
    reasoning = secrets.token_hex(28)
    monkeypatch.setenv("ARK_API_KEY", secret)
    monkeypatch.setenv("PATH", str(tmp_path))
    requests = []

    async def post(self, url, **kw):
        assert url == "https://ark.cn-beijing.volces.com/api/v3/chat/completions"
        assert kw["headers"]["Authorization"] == "Bearer " + secret
        body = kw["json"]
        assert body["model"] == "deepseek-v4-1-flash-261214"
        assert body["thinking"]["type"] == ("enabled" if thinking else "disabled")
        assert body.get("reasoning_effort") == ("high" if thinking else None)
        assert len(body["messages"]) == 2 and reasoning not in str(body)
        requests.append(body)
        data = json.loads(body["messages"][-1]["content"])
        result = await fixture("plan" if "list" in data else "write", "", data)
        return httpx.Response(
            200,
            json={
                "model": body["model"],
                "usage": {
                    "prompt_tokens": 15,
                    "completion_tokens": 2,
                    "prompt_tokens_details": {"cached_tokens": 0},
                },
                "choices": [
                    {
                        "message": {"content": result, "reasoning_content": reasoning},
                        "finish_reason": "stop",
                    }
                ],
            },
        )

    monkeypatch.setattr(httpx.AsyncClient, "post", post)
    args = ["--root", str(tmp_path), "study", p.id, "ark"]
    assert await asyncio.to_thread(main, ["--root", str(tmp_path), "selftest"]) == 0
    result = await lite.study(p, "ark", thinking=thinking)
    assert result["calls"] == len(requests) == 3
    assert 0 < result["charged"] <= 355000
    assert (await show(p))["effort"] == ("high" if thinking else "disabled")
    scrub(p, secret)
    scrub(p, reasoning)
    assert await asyncio.to_thread(main, args[:-1]) == 1


async def test_no_fallback_or_changed_account(tmp_path, monkeypatch):
    p = Project.create(tmp_path, "Test")
    add(p, "sample")
    monkeypatch.setenv("ARK_API_KEY", secrets.token_hex(32))

    async def denied(self, *args):
        self.bind_owner(("other", "workspace"))
        pytest.fail("account mismatch accepted")

    async def forbidden(*args):
        pytest.fail("provider fallback")

    monkeypatch.setattr(Astra, "complete", denied)
    monkeypatch.setattr(Ark, "complete", forbidden)
    with pytest.raises(ResearchError, match="account_changed"):
        await lite.study(p, account="wrong")
    assert p.version().head == 0


async def test_reconcile_and_rollback(tmp_path):
    p = Project.create(tmp_path, "Test")
    add(p, "before")
    await lite.study(p, fixture=fixture)
    before = await show(p)
    marker = secrets.token_hex(18)
    (key,) = add(p, marker)

    async def reconcile(role, instructions, data):
        if role == "reconcile":
            return json.dumps([[data["earlier"][0]["id"], data["later"][0]["id"]]])
        return await fixture(role, instructions, data)

    await lite.study(p, fixture=reconcile)
    assert [r["body"] for r in (await show(p))["entries"]] == [marker]
    p.revoke(key, 1)
    assert (await show(p))["entries"] == before["entries"]
    scrub(p, marker)


async def test_legacy_then_lite(tmp_path, monkeypatch):
    from dreaming.agent import runtime
    from jarvis_connectors.dreamhost.service import study as old_study

    p = Project.create(tmp_path, "Upgrade")
    add(p, "original article")
    with p.connection(write=True) as db:
        db.execute("ALTER TABLE project DROP COLUMN grant_epoch")

    async def legacy(cfg, session, *args):
        await session.call("read_sources", {"doc_ids": [1]})
        await session.call(
            "create_wiki", {"title": "original", "body": "legacy [1]", "sources": [1]}
        )

    monkeypatch.setattr(runtime, "research", legacy)
    await old_study(p)
    before = await show(p)
    await lite.study(p, fixture=fixture)
    after = await show(p)
    assert after["entries"][0] == before["entries"][0]
    assert after["entries"][1]["body"] == "original article"
    assert after["sources"] == before["sources"]
    assert (
        p.material(after["sources"][0]["id"], after["epoch"])[1].text
        == "original article"
    )
