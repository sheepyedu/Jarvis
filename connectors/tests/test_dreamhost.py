"""Real engine and cold SQLite/stdio, no paid model or user profile."""

import asyncio
import json
import sys
import zipfile
from argparse import Namespace
from contextlib import closing
from dataclasses import replace
from pathlib import Path
from uuid import uuid4

import pytest
from dreaming import ModelSettings, Notebook, StorageConflictError
from dreaming.agent import runtime
from dreaming.agent.coverage import Coverage
from dreaming.wiki.pipeline import WikiChange, WikiChanges
from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client

from jarvis_connectors.dreamhost import feishu
from jarvis_connectors.dreamhost.__main__ import execute, show
from jarvis_connectors.dreamhost.ledger import Project, ReplacementRequired
from jarvis_connectors.dreamhost.service import Reader, study
from jarvis_connectors.dreamhost.sources import Material, extract
from tools.check_distribution import engine_sandbox


def test_local_import_and_positions(tmp_path):
    m = Material("demo", "甲乙甲乙😀\n" * 800, ((0, "测试"),), "1", section=2100)
    docs = dict(m.library(str(uuid4()), 1))
    chunks = [c for cs in docs.values() for c in cs]
    assert len(docs) == 3
    pos = 0
    for c in chunks:
        c.verify_original(m.text)
        assert c.source_spans == ((pos, pos + len(c.text)),)
        pos += len(c.text)
    assert pos == len(m.text)
    csv = tmp_path / "a.csv"
    csv.write_bytes("列\r\n1\r\n".encode("utf-8-sig"))
    assert extract(csv).text == "列\r\n1\r\n"
    docx = tmp_path / "word.docx"
    with zipfile.ZipFile(docx, "w") as z:
        z.writestr(
            "word/document.xml", "<doc><p><t>甲</t><t>乙</t></p><p><t>😃</t></p></doc>"
        )
    assert extract(docx).text == "甲乙\n😃"
    from openpyxl import Workbook

    book = Workbook()
    book.active.append([1, 2, "=SUM(A1:B1)"])
    book.create_sheet("乙").append(["合计"])
    path = tmp_path / "book.xlsx"
    book.save(path)
    val = extract(path)
    assert (
        "C1==SUM(A1:B1)" in val.text
        and val.locate(0, len(val.text)) == "Sheet!1 – 乙!1"
    )


def test_pack_exemption_exact_path_and_digest(tmp_path):
    rel = Path("dreaming/agent/sandbox.py")
    data = (
        Path(__file__).resolve().parents[2] / "memorax-dreaming/src" / rel
    ).read_bytes()
    file = tmp_path / "dependencies" / rel
    file.parent.mkdir(parents=True)
    file.write_bytes(data)
    assert engine_sandbox(file, tmp_path)
    (tmp_path / "sandbox.py").write_bytes(data)
    assert not engine_sandbox(tmp_path / "sandbox.py", tmp_path)
    file.write_bytes(data + b"\n")
    assert not engine_sandbox(file, tmp_path)


def test_feishu_pinned_text_export():
    class Connection:
        identity = ("app", "u")
        permission = True
        calls = 0

        def get(self, path, **kw):
            if path.endswith("get_node"):
                return {"node": {"obj_type": "docx", "obj_token": "x123"}}
            if path.endswith("auth"):
                assert kw["action"] == "export"
                return {"auth_result": self.permission}
            if path.endswith("raw_content"):
                return {"content": "报告"}
            assert path == "/docx/v1/documents/x123"
            self.calls += 1
            return {
                "document": {
                    "document_id": "x123",
                    "revision_id": self.revision(),
                    "title": "标题",
                }
            }

        def revision(self):
            return 1

    target = "https://example.feishu.cn/wiki/abC"
    assert feishu.snapshot(target, Connection)[1].text == "报告"
    with pytest.raises(feishu.Problem):
        feishu.snapshot("https://feishu.cn.example.com/docx/x", Connection)
    Connection.revision = lambda self: self.calls
    with pytest.raises(feishu.Problem, match="changed"):
        feishu.snapshot(target, Connection)
    Connection.permission = False
    with pytest.raises(feishu.Problem, match="export_forbidden"):
        feishu.snapshot(target, Connection)


@pytest.fixture
def project(tmp_path):
    p = Project.create(tmp_path, "same name")
    source = tmp_path / "a.txt"
    source.write_text("港口营收12亿")
    p.ingest([source])
    return p


@pytest.fixture
def scripted(monkeypatch):
    records = []

    async def act(settings, session, prompt, instructions):
        lib = session.library
        records.append(
            (
                prompt,
                [d.text for d in lib.docs.values()],
                [p.body for p in lib.vault.base.values()],
                [n.text for n in session.notebook.base.values()],
            )
        )
        n = lib.starting[0]
        for tool, args in [
            ("read_sources", {"doc_ids": [n], "size": 200}),
            (
                "create_wiki",
                {"title": f"Study {n}", "body": f"Source [{n}]", "sources": [n]},
            ),
            ("save_note", {"text": lib.docs[n].text[:10], "evidence": [f"doc:{n}"]}),
        ]:
            result = await session.call(tool, args)
            assert "error" not in result, result

    monkeypatch.setattr(runtime, "research", act)
    return records


@pytest.mark.asyncio
async def test_rollback_pinned_session_no_uncited_residue_and_regrant(
    project, scripted, tmp_path
):
    p = project
    await study(p, "codex")
    first = await show(p)
    assert first["head"] == 1 and len(first["entries"]) == 2
    b = tmp_path / "secret-marker.txt"
    b.write_text("secret-marker 港口营收1.2亿")
    with closing(await Reader.open(p)) as pinned:
        (key,) = p.ingest([b])
        assert p.ingest([b]) == [key]
        assert len((await p.snapshot(pinned=True)).sources) == 1
        await study(p, "codex")
        assert len((await pinned.call("list_knowledge"))["items"]) == 2
        with closing(await Reader.open(p)) as r:
            row = (await r.call("search_raw", query="secret-marker"))["items"][0]
            handle = row["evidence"][0]
            assert (
                "secret-marker"
                in (await r.call("read_evidence", handle=handle))["text"]
            )
            # A valid page citing only A can carry text from B in its body.
            s = await p.snapshot()
            page = s.pages[0]
            tainted = replace(page, version=2, body="secret-marker")
            delta = WikiChanges(
                (WikiChange(1, tainted),),
                await Notebook.load(s.store, s.scope),
                tuple(s.chunks[ref.key] for ref in page.citations),
                Coverage(),
            )
            await p.publish(s, delta, {})
            assert "secret-marker" in (await p.snapshot()).pages[0].body
            assert p.revoke(key, 1).head == 1
            with pytest.raises(StorageConflictError):
                await r.call("read_evidence", handle=handle)
            with pytest.raises(StorageConflictError):
                await pinned.call("list_knowledge")
            assert (await show(p))["entries"] == first["entries"]
            await study(p, "codex")
            assert "secret-marker" not in str(scripted[-1])
            assert p.ingest([b]) != [key]
            with pytest.raises(StorageConflictError):
                await r.call("read_evidence", handle=handle)
    other = Project.create(tmp_path, "same name")
    assert not (await other.snapshot()).pages


@pytest.mark.asyncio
async def test_late_writer_rejected_and_tombstone_replayed(project, scripted, tmp_path):
    p = project
    await study(p, "codex")
    s = await p.snapshot()
    page = s.pages[0]
    dead = WikiChange(
        1,
        replace(page, version=2, body="", documents=(), citations=()),
        True,
        "retired",
    )
    await p.publish(
        s,
        WikiChanges((dead,), await Notebook.load(s.store, s.scope), (), Coverage()),
        {},
    )
    restored = await p.snapshot()
    assert not restored.pages
    with pytest.raises(StorageConflictError, match="Wiki page changed"):
        await p.publish(
            restored,
            WikiChanges(
                (WikiChange(0, page),),
                await Notebook.load(restored.store, s.scope),
                tuple(restored.chunks.values()),
                Coverage(),
            ),
            {},
        )
    late = await p.snapshot()
    delta = WikiChanges((), await Notebook.load(late.store, s.scope), (), Coverage())
    path = tmp_path / "a.txt"
    path.write_text("revised")
    with pytest.raises(ReplacementRequired) as impact:
        p.ingest([path])
    assert impact.value.impact["releases"] == 2
    (key,) = p.ingest(
        [path], choice="replace", confirmation=impact.value.impact["confirmation"]
    )
    with pytest.raises(StorageConflictError, match="Concurrent"):
        await p.publish(late, delta, {})
    cold = await p.snapshot()
    assert cold.manifest[key] == 2 and not cold.pages and cold.version.head == 0
    assert not await cold.store.load_notes(cold.scope)


@pytest.mark.asyncio
async def test_no_coverage_gain_vs_section_focus(project, scripted):
    p = project
    p.add(
        p.version(),
        [("long", Material("long", "甲" * 8000, ((0, "测试"),), "1", section=4000))],
    )
    s = await p.snapshot()
    docs = [d for d, chunks in s.library.items() if chunks[0].title.startswith("§")]
    gains = [
        (await study(p, "codex", focus=[doc]))["gain"]
        for doc in (docs[0], docs[0], docs[1])
    ]
    assert gains == [200, 0, 200]
    s = await p.snapshot()
    assert s.covered(docs[0]) == s.covered(docs[1]) == 200


@pytest.mark.asyncio
async def test_mid_run_revocation_cancels(project, monkeypatch):
    entered = asyncio.Event()
    stopped = asyncio.Event()

    async def wait(*args):
        entered.set()
        try:
            await asyncio.Event().wait()
        finally:
            stopped.set()

    monkeypatch.setattr(runtime, "research", wait)
    state = await project.snapshot()
    task = asyncio.create_task(study(project, "codex"))
    await asyncio.wait_for(entered.wait(), 3)
    project.revoke(next(iter(state.sources)), 1)
    with pytest.raises(StorageConflictError):
        await asyncio.wait_for(task, 3)
    assert stopped.is_set() and project.version().head == 0


@pytest.mark.asyncio
async def test_real_stdio_tools(project, scripted, tmp_path):
    await study(project, "codex")
    v = project.version()
    project.share("release", (v.generation, v.head, v.epoch))
    params = StdioServerParameters(
        command=sys.executable,
        args=[
            "-m",
            "jarvis_connectors.dreamhost",
            "--root",
            str(tmp_path),
            "serve-mcp",
            project.id,
        ],
    )
    async with stdio_client(params) as (r, w), ClientSession(r, w) as session:
        await session.initialize()
        tools = (await session.list_tools()).tools
        assert {t.name for t in tools} == {
            "search_raw",
            "read_knowledge",
            "list_knowledge",
            "read_evidence",
            "build_context",
        }
        assert all(t.annotations.readOnlyHint for t in tools)
        result = await session.call_tool(
            "build_context", {"query": "港口", "budget": 1100}
        )
        data = result.structuredContent or json.loads(result.content[0].text)
        h = data["items"][0]["evidence"][0]
        assert (
            "港口"
            in (await session.call_tool("read_evidence", {"handle": h})).content[0].text
        )
        project.revoke(next(iter((await project.snapshot()).sources)), 1)
        assert (await session.call_tool("read_evidence", {"handle": h})).isError


def test_explicit_credential_boundaries(tmp_path):
    with pytest.raises(ValueError):
        ModelSettings(model="x", codex_login=tmp_path / "auth.json", api_key="fixture")
    command = runtime._command("codex", "gpt-6.3-astra", None, native=False)
    assert (
        'model_reasoning_effort="high"' in command
        and "features.shell_tool=false" in command
    )
    assert not any("seed" in x for x in command)


@pytest.mark.asyncio
async def test_budget_and_exact_approved_manifest(project, scripted):
    state = project.version()
    config = lambda provider, observe: ModelSettings(model="fixture", api_key="unused")
    with pytest.raises(ValueError):
        await study(project, "ark", configure=config, calls=49)
    with pytest.raises(ValueError):
        await study(project, "codex", configure=config, calls=49)
    expected = (state.generation, state.head)
    result = await study(project, "ark", configure=config, calls=20, expected=expected)
    assert result["lead_calls"] == 20
    assert "up to 20 tool calls" in scripted[-1][0]
    with pytest.raises(StorageConflictError):
        await study(project, "ark", configure=config, expected=expected)
    assert len(scripted) == 1


@pytest.mark.asyncio
async def test_preview_atomic_import_and_revision(project, tmp_path):
    state = await project.snapshot()
    key = next(iter(state.sources))
    args = Namespace(
        root=tmp_path,
        action="preview",
        project=project.id,
        source=key,
        offset=0,
        epoch=state.version.epoch,
    )
    assert (await execute(args))["text"] == "港口营收12亿"
    changed = tmp_path / "a.txt"
    changed.write_text("😀" * 6001)
    with pytest.raises(ValueError):
        project.ingest([changed, tmp_path / "missing"])
    assert project.version() == state.version
    with pytest.raises(ReplacementRequired) as impact:
        project.ingest([changed])
    project.ingest(
        [changed], choice="replace", confirmation=impact.value.impact["confirmation"]
    )
    with pytest.raises(ValueError, match="Expired"):
        await execute(args)
    args.epoch += 1
    args.offset = 6000
    assert (await execute(args))["text"] == "😀"


@pytest.mark.asyncio
async def test_publication_race(project, scripted):
    loser = await project.snapshot()
    delta = WikiChanges(
        (), await Notebook.load(loser.store, loser.scope), (), Coverage()
    )
    await study(project, "codex")
    with pytest.raises(StorageConflictError):
        await project.publish(loser, delta, {})
    assert len((await project.snapshot()).pages) == 1
    with project.connection() as db:
        assert db.execute("SELECT count(*) FROM releases").fetchone()[0] == 1


@pytest.mark.asyncio
async def test_default_remains_astra_even_with_ark_credentials(
    project, scripted, monkeypatch
):
    monkeypatch.setenv("ARK_API_KEY", "unused")
    result = await study(project)
    assert result["model"] == "gpt-6.3-astra" and result["lead_calls"] == 48
    assert "unused" not in json.dumps(result)
