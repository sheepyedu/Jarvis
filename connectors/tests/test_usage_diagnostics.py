"""Usage diagnostics run on generated databases only, including the nested CLI reader."""

import json
import sqlite3
from contextlib import closing

import pytest

from jarvis_connectors.core import Store, reason
from jarvis_connectors.jarvis import reader
from jarvis_connectors.mac import UsageSource, commands, source_failure


def source(path):
    with closing(sqlite3.connect(path)) as db:
        db.executescript("""
            CREATE TABLE ZOBJECT(ZUUID,ZVALUESTRING,ZSTREAMNAME,ZSOURCE,ZSTARTDATE,ZENDDATE,ZVALUEINTEGER);
            INSERT INTO ZOBJECT VALUES('id','bundle','/app/usage',NULL,800000000,800000006,NULL);
        """)


def fixture(tmp_path, monkeypatch):
    db = Store(tmp_path / "connectors")
    path = tmp_path / "synthetic.db"
    monkeypatch.setattr(commands, "Store", lambda: db)
    monkeypatch.setattr(
        commands, "UsageSource", lambda *args: UsageSource(*args, path=path)
    )
    monkeypatch.setattr(reader, "ROOT", tmp_path)
    args = reader.parser(reader=True).parse_args(
        ["usage", "sync", "--start", "2026-05-01", "--end", "2026-06-01"]
    )
    return db, path, args


def test_usage_missing_bad_schema_and_recovery(tmp_path, monkeypatch, capsys):
    db, path, args = fixture(tmp_path, monkeypatch)
    assert reader.attempt(args) == {"ok": False, "error": "usage_missing"}
    assert db.status()[0]["last_error"] == "usage_missing"
    with closing(sqlite3.connect(path)) as cache:
        # Old probe count used to pass for this table, but sync needs additional columns.
        cache.execute(
            "CREATE TABLE ZOBJECT(ZVALUESTRING,ZSTARTDATE,ZENDDATE,ZSTREAMNAME,ZSOURCE)"
        )
    assert commands.main("usage", ["probe"]) == 1
    assert json.loads(capsys.readouterr().err) == {"error": "usage_schema"}
    assert reader.attempt(args) == {"ok": False, "error": "usage_schema"}
    assert db.status()[0]["last_error"] == "usage_schema"
    path.unlink()
    source(path)
    before = path.read_bytes()
    assert reader.attempt(args)["result"]["records"] == 1
    assert db.status()[0]["last_error"] is None
    assert before == path.read_bytes()


def test_usage_lock_retry_then_permissions_do_not_leak_or_erase(tmp_path, monkeypatch):
    db, path, args = fixture(tmp_path, monkeypatch)
    source(path)
    seen = []
    connect = sqlite3.connect

    def replacement(name, *args, **kwargs):
        if str(name).startswith(path.as_uri()):
            seen.append(name)
            if len(seen) == 1:
                error = sqlite3.OperationalError("private/path/or/statement")
                error.sqlite_errorcode = sqlite3.SQLITE_BUSY
                raise error
            if len(seen) > 2:
                raise PermissionError("private/path/or/statement")
        return connect(name, *args, **kwargs)

    monkeypatch.setattr(sqlite3, "connect", replacement)
    assert reader.attempt(args)["result"]["records"] == 1
    assert len(seen) == 2
    assert reader.attempt(args) == {"ok": False, "error": "usage_permission"}
    assert len(seen) == 3
    state = db.status()[0]
    assert state["last_error"] == "usage_permission"
    assert state["last_ok"] and state["total"] == 1
    assert "private" not in json.dumps(state)
    assert reason(RuntimeError("usage_permission /private")) == "RuntimeError"


@pytest.mark.parametrize(
    ("code", "name"),
    [
        (sqlite3.SQLITE_LOCKED, "usage_busy"),
        (sqlite3.SQLITE_CANTOPEN, "usage_db_unavailable"),
        (sqlite3.SQLITE_PERM, "usage_permission"),
        (sqlite3.SQLITE_CORRUPT, "usage_damaged"),
    ],
)
def test_classify_sqlite_source(code, name):
    ex = sqlite3.OperationalError("private")
    ex.sqlite_errorcode = code
    assert source_failure(ex) == name


def test_unwritable_destination_is_distinct_from_protected_source(
    tmp_path, monkeypatch
):
    _, path, args = fixture(tmp_path, monkeypatch)
    source(path)

    def unavailable():
        raise PermissionError("private/path/or/statement")

    monkeypatch.setattr(commands, "Store", unavailable)
    assert reader.attempt(args) == {"ok": False, "error": "local_cache_unavailable"}
