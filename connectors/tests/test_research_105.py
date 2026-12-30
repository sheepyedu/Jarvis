"""Release 1.05. Nothing in this suite needs model credentials."""

import asyncio
import json
from argparse import Namespace
from types import SimpleNamespace

import pytest
from dreaming import StorageConflictError
from dreaming.agent import runtime
from jarvis_connectors.dreamhost.__main__ import execute, show
from jarvis_connectors.dreamhost.anchors import amounts, locate, numbers
from jarvis_connectors.dreamhost.ledger import Project, ReplacementRequired
from jarvis_connectors.dreamhost.service import Reader, study


def grant(p, mode):
    v = p.version()
    p.share(mode, (v.generation, v.head, v.share_epoch))


@pytest.fixture
def project(tmp_path):
    p = Project.create(tmp_path, "private")
    doc = tmp_path / "report.txt"
    doc.write_text("清河公司本期营收为-35.00万元。" * 15)
    p.ingest([doc])
    return p


@pytest.mark.asyncio
@pytest.mark.parametrize("action", ["private", "revoke", "replace"])
async def test_live_grants(project, tmp_path, monkeypatch, action):
    p = project
    grant(p, "raw")
    started, resume = asyncio.Event(), asyncio.Event()

    async def script(cfg, session, *_):
        await session.call("read_sources", {"doc_ids": [1]})
        started.set()
        await resume.wait()
        cfg.authorize()
        await session.call(
            "create_wiki", {"title": "报告", "body": "本期 [1]", "sources": [1]}
        )

    monkeypatch.setattr(runtime, "research", script)
    reader = await Reader.open(p, external=True)
    handle = (await reader.call("search_raw", query="营收"))["items"][0]["evidence"][0]
    before = p.version()
    running = asyncio.create_task(study(p))
    await asyncio.wait_for(started.wait(), 3)
    if action == "private":
        grant(p, "private")
    elif action == "revoke":
        p.revoke(next(iter((await p.snapshot()).sources)), 1)
    else:
        doc = tmp_path / "report.txt"
        doc.write_text("改版")
        with pytest.raises(ReplacementRequired) as e:
            p.ingest([doc])
        p.ingest([doc], choice="replace", confirmation=e.value.impact["confirmation"])
    with pytest.raises(StorageConflictError):
        await reader.call("read_evidence", handle=handle)
    reader.close()
    assert p.version().share_epoch > before.share_epoch
    resume.set()
    if action == "private":
        assert (await running)["head"] == 1
        assert p.version().grant_epoch == before.grant_epoch
    else:
        with pytest.raises(StorageConflictError):
            await running
        assert p.version().grant_epoch > before.grant_epoch
        assert p.version().head == 0
    with pytest.raises(PermissionError):
        await Reader.open(p, external=True)


@pytest.mark.asyncio
async def test_legacy_database_upgrade(project):
    p = project
    with p.connection(write=True) as db:
        db.execute("ALTER TABLE project DROP COLUMN grant_epoch")
        db.execute("UPDATE project SET epoch=6")
    assert p.version().grant_epoch == 6
    grant(p, "raw")
    assert p.version().grant_epoch == 6 and p.version().share_epoch == 7
    with pytest.raises(StorageConflictError):
        p.share("raw", (p.version().generation, 0, 6))


@pytest.mark.asyncio
async def test_focus_history_and_default_coverage(project, tmp_path, monkeypatch):
    p = project
    prompt = []

    async def script(cfg, session, *_):
        prompt.append((cfg.brief, session.left, session.library.starting))
        n = session.library.starting[0]
        await session.call("read_sources", {"doc_ids": [n], "size": 100})
        if not session.library.vault.pages:
            await session.call(
                "create_wiki", {"title": "报告", "body": "本期 [1]", "sources": [1]}
            )

    monkeypatch.setattr(runtime, "research", script)
    await study(p)
    grant(p, "release")
    previous = await p.snapshot()
    old = next(iter(previous.sources))
    doc = tmp_path / "report.txt"
    doc.write_text("清河公司营收更正为20.00万元。")
    with pytest.raises(ReplacementRequired) as e:
        p.ingest([doc])
    new = p.ingest([doc], choice="copy", confirmation=e.value.impact["confirmation"])[0]
    data = await show(p)
    assert (
        data["sources"][0]["historical"] and data["sources"][0]["superseded_by"] == new
    )
    # A frozen older grant cannot see the replacement, including its identity.
    r = await Reader.open(p, external=True)
    assert new not in json.dumps(await r.call("search_raw", query="营收"))
    assert not r.superseded
    r.close()
    grant(p, "raw")
    r = await Reader.open(p, external=True)
    item = next(
        i
        for i in (await r.call("search_raw", query="营收"))["items"]
        if i["id"].startswith(old)
    )
    assert item["historical"]
    assert (await r.call("read_evidence", handle=item["evidence"][0]))[
        "superseded_by"
    ] == new
    r.close()
    seg = data["sources"][1]["segments"][0]
    await study(p, focus=[seg["id"]], conflicts=True, expanded=True)
    assert prompt[0][1] == 260000 and prompt[1][1:] == (355000, [seg["number"]])
    assert "历史口径" in prompt[1][0] and "口径冲突与更正" in prompt[1][0]
    assert '"read":[[0,100]]' in prompt[1][0] and '"missing":[[100,' in prompt[1][0]
    with pytest.raises(ValueError):
        await study(p, focus=["expired"])


@pytest.mark.asyncio
async def test_local_projection_and_direct_read(project, tmp_path, monkeypatch):
    p = project
    grant(p, "raw")
    first = await Reader.open(p, external=True)
    assert not first.index.reused
    first.close()
    second = await Reader.open(p, external=True)
    assert second.index.reused
    row = (await second.call("search_raw", query="营收"))["items"][0]
    second.close()
    data = await show(p)
    source = data["sources"][0]["id"]

    async def forbid():
        pytest.fail("hot preview replayed ledger")

    monkeypatch.setattr(p, "snapshot", forbid)
    assert await show(p) == data
    monkeypatch.setattr(Project, "snapshot", forbid)
    params = Namespace(
        root=tmp_path,
        project=p.id,
        source=source,
        epoch=p.version().epoch,
        action="preview",
        offset=0,
    )
    assert (await execute(params))["text"] == row["text"]
    params.action, params.chunk = "evidence", row["id"]
    assert (await execute(params))["text"] == row["text"]
    p.revoke(source, 1)
    with p.connection() as db:
        assert db.execute("SELECT count(*) FROM projection").fetchone()[0] == 0
    with pytest.raises(ValueError):
        await execute(params)


def test_sign_unit_mask_offset_and_qualitative():
    text = "1. 毛利-53.08万元 [2]，增长53.08% 与 1[2]3，W42、§9，2 份"
    assert numbers(text) == ["-53.08万元", "53.08%"]
    assert all(text[a:b] == t for t, a, b in amounts(text))
    chunks = {
        str(i): SimpleNamespace(text="该文件已归档", source_spans=[(0, 9)])
        for i in range(30)
    }
    chunks["27"].text = "控制权变更一票否决权，违约金-53.08万元"
    refs = [SimpleNamespace(key=k) for k in chunks]
    page = SimpleNamespace(title="条款", body="控制权变更一票否决权", citations=refs)
    assert locate(page, chunks)[0][0].key == "27"
    from dreaming.agent.notes import Reference

    page.citations = [Reference("chunk", "27", "1")]
    directory = SimpleNamespace(
        title="目录", body="违约金-53.08万元 vs 53.08%", citations=(), links=["W1"]
    )
    direct, hits = locate(directory, chunks, {"W1": page})
    assert direct == [] and hits["-53.08万元"] and not hits["53.08%"]


@pytest.mark.parametrize(
    "cfg",
    [
        '[model_providers.openai]\nbase_url="https://example.invalid"',
        'openai_base_url="https://example.invalid"',
        'chatgpt_base_url="https://example.invalid"',
        '[otel]\nexporter="otlp-http"',
        '[otel]\ntrace_exporter={otlp-http={endpoint="https://example.invalid"}}',
        'profile="unsafe"',
    ],
)
def test_deny_redirects(tmp_path, cfg):
    (tmp_path / "config.toml").write_text(cfg)
    with pytest.raises(runtime.ResearchError, match="unsafe_config"):
        runtime._isolate(tmp_path, tmp_path)


def test_disable_each_mcp_and_notify(tmp_path):
    (tmp_path / "config.toml").write_text(
        'notify=["tool"]\n[mcp_servers.private-test]\ncommand="tool"'
    )
    safe = runtime._isolate(tmp_path, tmp_path)
    assert "notify=[]" in safe and "mcp_servers.private-test.enabled=false" in safe
    assert runtime.category("login service network timeout") == "transport"
    assert runtime.category("unexpected login prompt format") == "provider_failed"
    assert runtime.category("login required") == "login_required"


@pytest.mark.asyncio
async def test_overview_pairs_are_scoped(project, tmp_path):
    p = project
    grant(p, "raw")
    newer = tmp_path / "correction.txt"
    newer.write_text("清河公司本期营收修订为-30.00万元。")
    p.ingest([newer])
    r = await Reader.open(p, external=True)
    assert len((await r.call("search_raw", query="有无矛盾"))["items"]) <= 1
    assert not r.index.paired
    r.close()
    grant(p, "raw")
    r = await Reader.open(p, external=True)
    result = await r.call("search_raw", query="有无矛盾")
    assert len(result["items"]) == 2
    assert len(r.index.paired) == 2
    r.close()


def test_overview_preserves_narrow_questions():
    from jarvis_connectors.dreamhost.conflicts import overview

    assert overview("这批资料里有哪些数字互相对不上？")
    assert overview("有无矛盾") and overview("数字冲突")
    assert overview("Find discrepancies across reports")
    assert not overview("南城集团2024年披露的净收入有无矛盾")
    assert not overview("山麓制造口径冲突")
