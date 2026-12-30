"""Exercise the production desktop protocol without a CLI login or an external send."""

import asyncio
import base64
import hashlib
import json
import os
import sqlite3
import subprocess
import sys
from uuid import uuid4

import pytest
from dreamlite.writer import Exhausted, Meter
from jarvis_connectors.dreamhost.__main__ import execute
from jarvis_connectors.dreamhost.ledger import Library
from jarvis_connectors.dreamhost.lite import FlowBridge, Interrupted


class Desktop:
    def __init__(self, root):
        self.root = root
        self.index = root / "index-v1.json"
        self.index.write_text("{}")
        self.requests = []
        self.exchange = self.answer
        self.project = self.call("create", name="Pilot")["id"]

    def upload(self, text, name="report.txt", origin=None):
        source = origin or str(uuid4()).upper()
        folder = str(uuid4()).upper()
        raw = text.encode()
        (self.root / folder).mkdir()
        (self.root / folder / name).write_bytes(raw)
        index = json.loads(self.index.read_text())
        index[source] = {
            "id": source,
            "name": name,
            "folder": folder,
            "size": len(raw),
            "digest": base64.b64encode(hashlib.sha256(raw).digest()).decode(),
        }
        self.index.write_text(json.dumps(index))
        return source, folder

    def withdraw(self, key):
        index = json.loads(self.index.read_text())
        row = index.pop(key)
        self.index.write_text(json.dumps(index))
        path = self.root / row["folder"] / row["name"]
        path.unlink()
        path.parent.rmdir()

    def call(self, command, **request):
        return asyncio.run(
            execute(
                Library(self.root),
                dict(
                    command=command,
                    project=self.project if hasattr(self, "project") else None,
                    **request,
                ),
                self.exchange,
            )
        )

    async def answer(self, role, prompt, fingerprint):
        self.requests.append((role, prompt))
        assert hashlib.sha256(self.index.read_bytes()).hexdigest() == fingerprint
        if role == "plan":
            return "[1]"
        if role == "reconcile":
            return "[]"
        items = json.loads(prompt.rsplit("\n", 1)[1])["passages"]
        return json.dumps(
            {
                "notes": [
                    {
                        "title": row["file"],
                        "text": row["text"][:150],
                        "sources": [row["id"]],
                    }
                    for row in items
                ]
            }
        )

    def attach(self, *records):
        return self.call(
            "add", epoch=self.call("show")["epoch"], selection=dict(records)
        )

    def approve(self):
        view = self.call("show")
        return {"epoch": view["epoch"], "confirmed": view["sources"]}


def test_three_waves_revoke_and_repair(tmp_path):
    app = Desktop(tmp_path)
    sentinel = "sensitive-撤回測試-unique"
    a = app.upload(sentinel * 50, sentinel + ".txt")
    b = app.upload("survivor-body")
    app.attach(a, b)
    assert not app.requests
    ticket = app.approve()
    first = app.call("study", **ticket)
    assert len(first["notes"]) == 2 and first["calls"] == 1
    assert first["charged"] == sum(len(prompt) for _, prompt in app.requests)
    span = first["notes"][0]["spans"][0]
    assert (
        app.call("inspect", epoch=first["epoch"], span=span)["items"][0]["text"]
        == sentinel * 50
    )
    c = app.upload("independent")
    app.attach(c)
    app.call("study", **app.approve())
    assert "independent" in str(app.call("show")["notes"])
    app.requests.clear()
    app.withdraw(a[0])
    # Simulate a crash after material deletion. A fresh process must reconcile.
    for _ in range(2):
        assert app.call("sync")["failed"] == 0
    surviving = app.call("show")
    assert [s["repair"] for s in surviving["sources"]] == [True, False]
    assert [note["text"] for note in surviving["notes"]] == ["independent"]
    with pytest.raises(PermissionError):
        app.call("inspect", epoch=first["epoch"], span=span)
    with pytest.raises(PermissionError):
        app.call("study", **ticket)
    with pytest.raises(PermissionError):
        app.call("study", epoch=surviving["epoch"], confirmed=[])
    assert app.call("inspect", epoch=surviving["epoch"], term=sentinel)["items"] == []
    assert not app.requests
    for file in tmp_path.rglob("*"):
        if file.is_file():
            for enc in ("utf-8", "utf-16-le", "utf-16-be"):
                assert sentinel.encode(enc) not in file.read_bytes()
    approved = app.approve()
    restored = app.call("study", **approved)
    assert not any(s["repair"] for s in restored["sources"])
    assert "survivor-body" in str(app.requests) and sentinel not in str(app.requests)
    with pytest.raises(PermissionError):
        app.call("study", **approved)


def test_fanout_replacement_and_corrupt_sibling(tmp_path):
    app = Desktop(tmp_path)
    a = app.upload("revision-one")
    p = app.project
    q = app.call("create", name="Second")["id"]
    for project in [p, q]:
        app.project = project
        app.attach(a)
        app.call("study", **app.approve())
    (tmp_path / ".reading" / (str(uuid4()) + ".sqlite3")).write_bytes(b"corrupt")
    changed = app.upload("revision-two", origin=a[0])
    result = app.call("sync")
    assert result["failed"] == 1 and len(result["projects"]) == 2
    for project in [p, q]:
        app.project = project
        assert not app.call("show")["sources"]
        assert not app.call("show")["notes"]
        with pytest.raises(PermissionError):
            app.attach(a)
        assert app.attach(changed)["sources"][0]["origin"] == a[0]
        assert (
            b"revision-one"
            not in (tmp_path / ".reading" / (project + ".sqlite3")).read_bytes()
        )


@pytest.mark.parametrize("failure", ["digest", "link", "oversize", "bad", "empty"])
def test_atomic_import(tmp_path, failure):
    app = Desktop(tmp_path)
    a, b = app.upload("valid"), app.upload("content")
    path = tmp_path / b[1] / "report.txt"
    if failure == "digest":
        path.write_text("tamper!")
    if failure == "link":
        path.unlink()
        path.symlink_to(tmp_path / a[1] / "report.txt")
    if failure == "oversize":
        os.truncate(path, 26 * 1024**2)
    if failure == "bad":
        b = app.upload("unsupported", "test.ogg")
    if failure == "empty":
        b = app.upload(" ")
    with pytest.raises((ValueError, OSError)):
        app.attach(a, b)
    assert app.call("show")["sources"] == [] and not app.requests


@pytest.mark.parametrize("fail", ["blocked", "inflight", "scope", "replay", "disk"])
def test_aborted_run_cannot_publish(tmp_path, fail):
    app = Desktop(tmp_path)
    a = app.upload("initial")
    app.attach(a)
    ticket = app.approve()
    sends = []

    async def interrupt(*args):
        sends.append(1)
        reply = await app.answer(*args)
        if fail == "blocked":
            raise RuntimeError("provider refused")
        if fail == "inflight":
            app.withdraw(a[0])
            await execute(Library(tmp_path), {"command": "sync"}, None)
        if fail == "scope":
            app.upload("new", origin=a[0])
        if fail == "replay":
            with pytest.raises(PermissionError):
                await execute(
                    Library(tmp_path),
                    dict(command="study", project=app.project, **ticket),
                    None,
                )
            raise Interrupted
        return reply

    if fail == "disk":
        with Library(tmp_path).open(app.project) as db:
            db.db.execute("""CREATE TRIGGER full BEFORE UPDATE OF runs ON project
                             BEGIN SELECT RAISE(ABORT, 'no space'); END;""")
    app.exchange = interrupt
    with pytest.raises((PermissionError, Interrupted, sqlite3.IntegrityError)):
        app.call("study", **ticket)
    assert len(sends) == 1
    assert app.call("show")["notes"] == [] and app.call("show")["runs"] == 0
    with pytest.raises(PermissionError):
        app.call("study", **ticket)
    assert len(sends) == 1


def test_long_document_middle_and_partial_repair(tmp_path):
    app = Desktop(tmp_path)
    a = app.upload("withdraw-me")
    middle = "正文中段更正-320万元"
    b = app.upload("甲" * 36000 + middle + "乙" * 36000)
    app.attach(a, b)

    async def plan(*args):
        if args[0] == "plan":
            return "[1,2]"
        return await app.answer(*args)

    app.exchange = plan
    app.call("study", **app.approve())
    app.withdraw(a[0])
    view = app.call("show")
    assert view["sources"][0]["repair"]
    assert (
        middle
        in app.call("inspect", epoch=view["epoch"], term=middle)["items"][0]["text"]
    )
    app.requests.clear()
    current = app.call("study", **app.approve())
    assert middle in str(app.requests) and current["sources"][0]["repair"]
    for _ in range(9):
        if not current["sources"][0]["repair"]:
            break
        current = app.call("study", **app.approve())
    assert not current["sources"][0]["repair"]
    assert current["sources"][0]["covered"] == current["sources"][0]["size"]


def test_budget_and_fatal_bridge_errors():
    async def run():
        calls = []

        async def exchange(*args):
            calls.append(args)
            return "[]"

        backend = FlowBridge(exchange, lambda: None)
        backend.meter = Meter({"calls": 48, "reads": 355000}, lambda: None)
        for _ in range(48):
            await backend.complete("plan", "说明", {})
        with pytest.raises(Exhausted):
            await backend.complete("plan", "说明", {})
        assert len(calls) == 48 and backend.meter.left == 355000 - 48 * 5
        backend.meter = Meter({"calls": 48, "reads": 355000}, lambda: None)
        with pytest.raises(Exhausted):
            await backend.complete("write", "文" * 355000, {})
        assert len(calls) == 48

    asyncio.run(run())


def test_uncited_survivor_stays_pending(tmp_path):
    app = Desktop(tmp_path)
    secret = app.upload("sentinel withheld")
    remaining = app.upload("not cited")
    app.attach(secret, remaining)
    app.call("study", **app.approve())
    app.withdraw(secret[0])
    other = app.upload("new evidence", "other.txt")
    app.attach(other)

    async def cite_other(role, prompt, fingerprint):
        if role == "write":
            items = json.loads(prompt.rsplit("\n", 1)[1])["passages"]
            ids = [item["id"] for item in items if item["file"] == "other.txt"]
            return json.dumps(
                {"notes": [{"title": "new", "text": "evidence", "sources": ids}]}
            )
        return await app.answer(role, prompt, fingerprint)

    app.exchange = cite_other
    saved = app.call("study", **app.approve())
    assert saved["sources"][0]["repair"] and not saved["sources"][1]["repair"]
    assert app.call("sync")["projects"][0]["repairs"] == 1


def test_sqlite_hot_journal_recovery(tmp_path):
    app = Desktop(tmp_path)
    secret = "do-not-retain-row"
    first = app.upload(secret * 18000)
    remaining = app.upload("independent")
    app.attach(first, remaining)
    db = tmp_path / ".reading" / (app.project + ".sqlite3")
    result = subprocess.run(
        [
            sys.executable,
            "-I",
            "-c",
            """
import os, sqlite3, sys
db = sqlite3.connect(sys.argv[1])
db.execute("PRAGMA cache_size=2")
db.execute("BEGIN IMMEDIATE")
db.execute("UPDATE docs SET body=replace(body,'do-not-retain-row','stale-staged-data')")
os._exit(43)
""",
            str(db),
        ]
    )
    assert result.returncode == 43
    journal = db.with_name(db.name + "-journal")
    assert journal.is_file()
    app.withdraw(first[0])
    assert app.call("sync")["failed"] == 0
    assert not journal.exists() and len(app.call("show")["sources"]) == 1
    for file in db.parent.iterdir():
        data = file.read_bytes()
        assert secret.encode() not in data and b"stale-staged-data" not in data


def test_replaced_copy_and_stale_span_are_distinct(tmp_path):
    app = Desktop(tmp_path)
    source = app.upload("文件一")
    app.attach(source)
    saved = app.call("study", **app.approve())
    span = saved["notes"][0]["spans"][0]
    assert (
        app.call("inspect", epoch=saved["epoch"], span=span)["items"][0]["text"]
        == "文件一"
    )
    current = app.upload("文件二", origin=source[0])
    replacement = app.attach(current)
    assert replacement["sources"][0]["id"] != span[0] and replacement["notes"] == []
    with pytest.raises(PermissionError):
        app.call("inspect", epoch=saved["epoch"], span=span)


def test_repeat_preserves_provenance_without_duplicate_notes(tmp_path):
    app = Desktop(tmp_path)
    a = app.upload("same")
    b = app.upload("same")
    app.attach(a, b)
    first = app.call("study", **app.approve())
    again = app.call("study", **app.approve())
    assert len(first["notes"]) == 2 and first["notes"] == again["notes"]
    app.withdraw(a[0])
    assert app.call("show")["notes"] == []
    assert app.call("show")["sources"][0]["repair"]
