"""Publication boundaries and transport regression with a disposable real pipe peer."""

import io
import json
import sys
import zipfile
from types import SimpleNamespace
from uuid import uuid4

import pytest
from dreaming import ModelSettings, StorageConflictError
from dreaming.agent import runtime
from jarvis_connectors.dreamhost.__main__ import show
from jarvis_connectors.dreamhost.ledger import (
    Project,
    ReplacementRequired,
    decode_material,
)
from jarvis_connectors.dreamhost.service import Index, Reader, study
from jarvis_connectors.dreamhost.sources import Material, extract
from openpyxl import Workbook


def grant(p, mode):
    v = p.version()
    return p.share(mode, (v.generation, v.head, v.epoch))


def project(tmp):
    p = Project.create(tmp, "company")
    path = tmp / "report.txt"
    path.write_text("净利2175.47万元")
    p.ingest([path])
    return p


@pytest.mark.asyncio
async def test_opt_in_and_pinned_grants(tmp_path, monkeypatch):
    p = project(tmp_path)
    with pytest.raises(PermissionError):
        await Reader.open(p, external=True)
    assert grant(p, "raw") == 1
    r = await Reader.open(p, external=True)
    assert (await r.call("search_raw", query="净利"))["items"]
    assert not (await r.call("list_knowledge"))["items"]

    async def publish(cfg, session, *args):
        await session.call("read_sources", {"doc_ids": [1]})
        result = await session.call(
            "create_wiki", {"title": "净利", "body": "报告", "sources": [1]}
        )
        assert "error" not in result

    monkeypatch.setattr(runtime, "research", publish)
    await study(p)
    assert grant(p, "release") == 1
    with pytest.raises(StorageConflictError):
        await r.call("search_raw", query="净利")
    secret = tmp_path / "second.md"
    secret.write_text("canary")
    p.ingest([secret])

    async def noop(*args):
        return None

    monkeypatch.setattr(runtime, "research", noop)
    assert (await study(p))["gain"] == 0
    frozen = await Reader.open(p, external=True)
    assert not (await frozen.call("search_raw", query="canary"))["items"]
    assert (await frozen.call("list_knowledge"))["items"]
    assert grant(p, "private") == 0
    with pytest.raises(StorageConflictError):
        await frozen.call("list_knowledge")
    with pytest.raises(PermissionError):
        await Reader.open(p, external=True)


@pytest.mark.asyncio
async def test_confirm_copy_and_stale_plan(tmp_path):
    p = project(tmp_path)
    source = tmp_path / "report.txt"
    source.write_text("v2")
    with pytest.raises(ReplacementRequired) as e:
        p.ingest([source])
    old = e.value.impact["confirmation"]
    source.write_text("v3")
    with pytest.raises(StorageConflictError):
        p.ingest([source], choice="replace", confirmation=old)
    with pytest.raises(ReplacementRequired) as e:
        p.ingest([source])
    p.ingest([source], choice="copy", confirmation=e.value.impact["confirmation"])
    s = await p.snapshot()
    assert {m.text for m in s.sources.values()} == {"净利2175.47万元", "v3"}
    new = tmp_path / "revised.txt"
    new.write_text("v4")
    key = next(iter(s.sources))
    with pytest.raises(ReplacementRequired) as e:
        p.ingest([new], target=key)
    p.ingest(
        [new], choice="replace", confirmation=e.value.impact["confirmation"], target=key
    )
    assert (await p.snapshot()).sources[key].text == "v4"


def test_cached_and_uncached(tmp_path):
    book = Workbook()
    book.active.append([5, 2, "=A1-B1", "=B1/A1"])
    raw = io.BytesIO()
    book.save(raw)
    path = tmp_path / "sheet.xlsx"
    with zipfile.ZipFile(raw) as src, zipfile.ZipFile(path, "w") as dest:
        for entry in src.namelist():
            data = src.read(entry)
            if entry.endswith("sheet1.xml"):
                data = data.replace(b"<v />", b"<v></v>").replace(
                    b"</f><v></v>", b"</f><v>3</v>", 1
                )
            dest.writestr(entry, data)
    txt = extract(path).text
    assert "=A1-B1 [cache=3]" in txt and "=B1/A1 [cache=uncached]" in txt


def test_pdf_and_word(tmp_path, monkeypatch):
    class Pdf:
        is_encrypted = False

        def __init__(self, _):
            self.pages = [
                SimpleNamespace(extract_text=lambda: ""),
                SimpleNamespace(extract_text=lambda: body),
            ]

    monkeypatch.setattr("pypdf.PdfReader", Pdf)
    path = tmp_path / "pages.pdf"
    path.write_bytes(b"pdf")
    body = "Anchor"
    pdf = extract(path)
    assert (
        pdf.missing_pages == (1,)
        and pdf.text.endswith("\nAnchor")
        and "p.1" in pdf.text
    )
    body = ""
    visual = extract(path)
    assert visual.missing_pages == (1, 2)
    assert visual.text.count("[UNPARSED_VISUAL_PAGES]") == 2
    assert all(f"p.{i}" in visual.text for i in (1, 2))
    assert "Anchor" not in visual.text
    word = tmp_path / "table.docx"
    with zipfile.ZipFile(word, "w") as z:
        z.writestr(
            "word/document.xml",
            "<doc><body><tbl><tr><tc><p><t>金额</t></p></tc><tc><p><t>12</t></p></tc></tr></tbl></body></doc>",
        )
    assert extract(word).text == "金额\t12"


def test_old_and_new_partitions():
    text = "甲" * 1598 + "2175.47\n" + "乙" * 62392 + "\n开头"
    for source in (
        Material("t", text, ((0, "s"),), "a"),
        decode_material(
            json.dumps(
                {"title": "t", "text": text, "anchors": [[0, "s"]], "upstream": "a"}
            )
        ),
    ):
        docs = dict(source.library(str(uuid4()), 1))
        cs = [c for lst in docs.values() for c in lst]
        assert "".join(c.text for c in cs) == text
        assert all(len(c.text) <= 1600 for c in cs)
        assert any("2175.47" in c.text for c in cs) == (source.layout == 2)
        if source.layout == 2:
            assert next(iter(docs.values()))[-1].text.endswith("\n")


@pytest.mark.asyncio
async def test_numeric_anchor_and_all_citations(tmp_path, monkeypatch):
    p = Project.create(tmp_path, "large")
    path = tmp_path / "long.txt"
    path.write_text("甲" * 29000 + "净利2175.47" + "乙" * 6000)
    p.ingest([path])

    async def edit(cfg, session, *args):
        for a in (0, 18000):
            await session.call(
                "read_sources", {"doc_ids": [1], "start": a, "size": 18000}
            )
        await session.call(
            "create_wiki",
            {"title": "净利", "body": "净利2175.47 [1]，待核9999", "sources": [1]},
        )

    monkeypatch.setattr(runtime, "research", edit)
    await study(p)
    row = (await show(p))["entries"][0]
    assert row["evidence"][0]["number"] == 1 and row["anchors"][0]["offset"] == 29002
    assert row["anchors"][1]["chunk"] is None
    r = await Reader.open(p)
    a = await r.call("read_knowledge", layer="L3", key=row["id"], version=1)
    assert "2175.47" in (await r.call("read_evidence", handle=a["evidence"][0]))["text"]
    b = await r.call(
        "read_knowledge",
        layer="L3",
        key=row["id"],
        version=1,
        citation_start=a["next_citation"],
    )
    assert len(a["evidence"]) + len(b["evidence"]) == 22
    assert (await r.call("read_evidence", handle=b["evidence"][0]))["text"]


@pytest.mark.asyncio
async def test_search_quotas(tmp_path):
    p = project(tmp_path)
    p.add(
        p.version(),
        [("second", Material("Test", "中国电信发行市盈率及中签率", ((0, "s"),), "b"))],
    )
    index = Index(await p.snapshot())
    assert "中签率" in (await index.sparse("甲" * 200 + "中签率", None, 1))[0].text
    assert "净" in (await index.sparse("净", None, 1))[0].text
    assert "2175" in (await index.sparse("甲" * 200 + "2175", None, 1))[0].text


PEER = """
import json,sys
def emit(**x):
    print(json.dumps(x),flush=True)
for line in sys.stdin:
    msg=json.loads(line)
    if msg.get("method")=="initialized":continue
    if msg.get("method")=="initialize":emit(id=msg["id"],result={})
    elif msg.get("method")=="config/read":emit(id=msg["id"],result={"config":{}})
    elif msg.get("method")=="account/read":
        emit(id=msg["id"],result={"account":{"type":"chatgpt","email":"demo"}})
    elif msg.get("method")=="thread/start":
        assert msg["params"]["isolatedDynamicTools"]
        emit(id=msg["id"],result={"thread":{"id":"1"},"activePermissionProfile":{"id":"research"},
             "model":"gpt-6.3-astra","modelProvider":"openai","isolatedDynamicTools":True,"sandbox":{"type":"readOnly"}})
    elif msg.get("method")=="turn/start":
        emit(id=msg["id"],result={})
        for n,tool,args in [(21,"read_sources",{"doc_ids":[1]}),
          (22,"create_wiki",{"title":"Report","body":"Claim [1]","sources":[1]}),(23,"list_wiki",{})]:
            emit(id=n,method="item/tool/call",params={"tool":tool,"arguments":args})
    elif msg["id"]==23:
        assert msg["result"]["success"] is False
        emit(method="thread/tokenUsage/updated",params={"tokenUsage":{"last":{"inputTokens":1},
           "total":{"inputTokens":1,"outputTokens":2,"totalTokens":3,"cachedInputTokens":0}}})
        emit(method="item/completed",params={"item":{"type":"agentMessage","text":"DONE"}})
        emit(method="turn/completed",params={"turn":{"status":"completed"}})
"""


@pytest.mark.asyncio
@pytest.mark.parametrize("boundary", ["turn", "tool", "overflow"])
async def test_send_fence(tmp_path, monkeypatch, boundary):
    p = project(tmp_path)
    source = next(iter((await p.snapshot()).sources))
    binary = tmp_path / "codex"
    binary.write_text("#!" + sys.executable + "\n" + PEER)
    binary.chmod(0o700)
    monkeypatch.setenv("PATH", str(tmp_path))
    original = runtime._Server.send
    processes = []
    fired = []
    sent = []

    async def intercept(self, value):
        processes.append(self.proc)
        if (boundary == "turn" and value.get("method") == "turn/start") or (
            boundary == "tool" and value.get("id") == 21
        ):
            fired.append(True)
            p.revoke(source, 1)
        await original(self, value)
        sent.append(value)

    monkeypatch.setattr(runtime._Server, "send", intercept)
    if boundary == "overflow":
        metrics = await study(p, calls=2)
        assert len((await p.snapshot()).pages) == 1
        assert sum("tool" in e for e in metrics["events"]) == 2
        assert any(e.get("stage") == "limit" for e in metrics["events"])
    else:
        with pytest.raises(StorageConflictError):
            await study(p)
        assert fired and not p.version().head
        assert not any(m.get("id") == 21 for m in sent)
        if boundary == "turn":
            assert not any(m.get("method") == "turn/start" for m in sent)
    assert processes and all(p.returncode is not None for p in processes)


@pytest.mark.asyncio
async def test_login_store_and_errors(tmp_path):
    cfg = ModelSettings(model="gpt-6.3-astra", codex_login=tmp_path / "auth.json")
    assert not cfg.codex_login.exists()
    args = runtime._command("codex", cfg.model, None, False)
    assert not any("credentials_store" in a for a in args)
    assert "model_context_window=250000" in args
    assert "model_auto_compact_token_limit=222000" in args
    assert runtime.category({"codexErrorInfo": "usageLimitExceeded"}) == "quota"
    assert runtime.category({"httpStatusCode": 401}) == "login_required"
    assert runtime.category({"codexErrorInfo": "modelNotFound"}) == "model_access"

    class Fake(runtime._Server):
        async def request(self, *args):
            return {"account": {"type": "chatgpt", "email": self.name}}

    server = Fake(None, None)
    server.bridge = SimpleNamespace(settings=cfg)
    server.name = "one"
    await server.check_account(1)
    server.name = "two"
    with pytest.raises(runtime.ResearchError, match="account_changed"):
        await server.check_account(2)


@pytest.mark.asyncio
async def test_million_character_bigram_regression(tmp_path):
    p = Project.create(tmp_path, "large")
    target = "中国电信发行市盈率及网上发行中签率"
    noise = " ".join(dict.fromkeys(target)) + " "
    p.add(
        p.version(),
        [
            (
                str(i),
                Material(
                    str(i),
                    ((target if i == 703 else noise * 5) + "甲" * 1600)[:1600],
                    ((0, "s"),),
                    str(i),
                ),
            )
            for i in range(704)
        ],
    )
    state = await p.snapshot()
    assert len(state.chunks) == 704
    for old in (True, False):
        r = Reader(p, state, legacy=old, raw_only=True)
        packet = await r.call("build_context", query=target, budget=8000, limit=8)
        found = []
        for item in packet["items"]:
            for handle in item["evidence"]:
                found.append((await r.call("read_evidence", handle=handle))["text"])
        assert any(target in row for row in found) is not old
        r.close()
