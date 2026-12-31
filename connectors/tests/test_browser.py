"""Synthetic histories only. Never inspect a developer's browser."""

import io
import json
import sqlite3
import sys
from contextlib import closing

import pytest

from jarvis_connectors.browser import BrowserConnector, Problem
from jarvis_connectors.browser.engine import clean, snapshot
from jarvis_connectors.browser_source import BrowserSource

CHROME = "chrome:Default"
SAFARI = "safari:Default"
UNIX = 1735689600


def chrome(path):
    path.parent.mkdir(parents=True)
    with closing(sqlite3.connect(path)) as db, db:
        db.executescript("""
        CREATE TABLE urls(id INTEGER PRIMARY KEY,url,title,hidden DEFAULT 0);
        CREATE TABLE visits(id INTEGER PRIMARY KEY,url,visit_time INTEGER,visit_duration,originator_cache_guid,transition);
        INSERT INTO urls VALUES(1,'https://arxiv.org/pdf/2401.12345.pdf?ref=neverPersist#here','Paper',0);
        INSERT INTO urls VALUES(2,'https://www.google.com/search?q=privateNeedle','privateNeedle - Google Search',0);
        INSERT INTO urls VALUES(3,'https://example.org/a','Hidden',1);
        INSERT INTO urls VALUES(4,'https://example.org/b','Frame',0);
        INSERT INTO urls VALUES(5,'https://github.com/a/repo/issues/25?foo=neverPersist','Issue',0);
        """)
        db.executemany(
            "insert into visits values(?,?,?,?,?,?)",
            [
                (
                    i,
                    k,
                    (UNIX + 11644473600) * 10**6,
                    35_000_000 if i == 1 else 0,
                    "other" if i == 6 else "",
                    3 if k == 4 else 0x20000000,
                )
                for i, k in enumerate([1, 2, 3, 4, 5, 1], 1)
            ],
        )


def safari(path):
    path.parent.mkdir(parents=True)
    with closing(sqlite3.connect(path)) as db, db:
        db.executescript("""
        CREATE TABLE history_items(id INTEGER PRIMARY KEY,url);
        CREATE TABLE history_visits(id INTEGER PRIMARY KEY,history_item,visit_time REAL,title,load_successful,http_non_get,synthesized,redirect_destination);
        INSERT INTO history_items VALUES(1,'https://docs.example.org/sensitive/path?foo=neverPersist');
        """)
        db.executemany(
            "insert into history_visits values(?,1,?,?,?,?,?,?)",
            [
                (
                    i,
                    UNIX - 978307200,
                    "说明文档",
                    int(i != 2),
                    int(i == 3),
                    int(i == 4),
                    5 if i == 5 else None,
                )
                for i in range(1, 6)
            ],
        )


@pytest.fixture
def setup(tmp_path):
    lib = tmp_path / "Library"
    cp = lib / "Application Support/Google/Chrome/Default/History"
    sp = lib / "Safari/History.db"
    chrome(cp)
    safari(sp)
    chrome(cp.parent.parent / "Profile 1/History")
    return BrowserConnector(tmp_path / "cache", lib), cp, sp


def test_import_and_search(setup):
    c, cp, sp = setup
    before = [x.read_bytes() for x in (cp, sp)]
    assert set(c.discover()) == {CHROME, SAFARI, "chrome:Profile 1"}
    assert c.probe(CHROME)["total"] == 6 and not c.db.exists()
    with pytest.raises(Problem, match="not_bound"):
        c.sync()
    with pytest.raises(Problem):
        c.bind([])
    c.bind([CHROME, SAFARI])
    assert not c.sync()["errors"]
    assert [x.read_bytes() for x in (cp, sp)] == before
    assert c.status()["available"] == 4
    assert all(not r["changed_or_new"] for r in c.sync()["results"].values())
    data = c.search()
    assert all(r["ts"] == UNIX * 1000 for r in data)
    assert data == c.search(limit=1) + c.search(cursor=data[0]["cursor"])
    assert len(c.search(local_only=True)) == 2
    assert len(c.search(min_seconds=30)) == 1
    assert c.search(keyword="文档")[0]["duration_ms"] is None
    assert c.search(domain="example.org")[0]["url"] == "https://docs.example.org"
    assert c.search(domain="badexample.org") == []
    assert c.search(kind="code")[0]["url"] == "https://github.com/a/repo"
    assert len(c.search(start="2025-01-01T08:00", end="2025-01-01T08:01")) == 4
    assert not c.search(end="2025-01-01T08:00")
    assert c.search(view="pages")[0]["visits"] == 2
    assert len(c.search(view="domains")) == 3
    assert len(list(BrowserSource(c).items(5, {}))) == 4
    for needle in [b"neverPersist", b"privateNeedle", b"sensitive/path"]:
        assert all(needle not in p.read_bytes() for p in c.home.iterdir())


def test_failure_reconciliation_and_binding(setup):
    c, cp, sp = setup
    c.bind([CHROME, SAFARI])
    c.sync()
    with closing(sqlite3.connect(cp)) as db, db:
        db.execute("delete from visits where url=1")
        db.execute("update urls set title='changed' where id=5")
    sp.rename(sp.with_suffix(".moved"))
    r = c.sync()
    assert r["errors"] == {SAFARI: "history_unavailable"}
    assert r["results"][CHROME]["removed"] == 2
    assert c.search(profile=SAFARI)
    assert c.search(profile=CHROME)[0]["title"] == "changed"
    c.bind([CHROME], exclude=["github.com"])
    assert not c.search()
    assert not c.sync()["errors"] and not c.search()
    c.paused.touch()
    assert c.sync()["paused"]
    with c.locked(), pytest.raises(Problem, match="sync_busy"):
        c.sync()


def test_chrome_lock_and_live_journal(setup):
    c, cp, _ = setup
    with closing(sqlite3.connect(cp)) as lock:
        lock.execute("BEGIN EXCLUSIVE")
        assert c.probe(CHROME)["mode"] == "memory_snapshot"
        lock.rollback()
    journal = cp.with_name("History-journal")
    journal.write_bytes(b"active!!")
    with pytest.raises(Problem, match="busy_journal"):
        snapshot(cp)


def test_wal(setup):
    c, _, sp = setup
    with closing(sqlite3.connect(sp)) as db:
        db.execute("PRAGMA journal_mode=WAL")
        db.execute("update history_visits set title='from WAL'")
        db.commit()
        c.bind([SAFARI])
        c.sync()
        assert c.search()[0]["title"] == "from WAL"


@pytest.mark.parametrize(
    "url,title",
    [
        ("file:///private/file", "doc"),
        ("chrome://settings", "settings"),
        ("http://127.0.0.1/", "server"),
        ("https://a:b@example.org", "credentials"),
        ("https://login.example.org", "Login"),
        ("https://example.org/oauth/callback?code=test", "test"),
        ("https://finance.memorax.net/work/authorize?state=synthetic&dpop_jkt=private", "MemoraX"),
        ("http://127.0.0.1:54001/work/callback?code=synthetic&state=private", "Jarvis"),
        ("http://127.0.0.1:54002/work/callback?error=access_denied&state=private", "Jarvis"),
        ("https://example.org/?token=private", "private"),
        ("https://example.org/search", "query"),
        ("https://example.org/", "My password"),
        ("https://example.org/a", "visitor@example.org"),
        ("https://a.local/path", "intranet"),
        ("https://[::1]/", "local"),
        ("https://news.example.org/", "Secret"),
    ],
)
def test_privacy(url, title):
    assert isinstance(clean(url, title, ["news.example.org"]), str)


def test_cli_boundary(setup, monkeypatch, capsys):
    from jarvis_connectors import cli
    from jarvis_connectors.browser import __main__ as entry

    c, _, _ = setup
    monkeypatch.setattr(entry, "BrowserConnector", lambda: c)
    monkeypatch.setattr(
        sys, "argv", ["jarvis-connect", "browser", "probe", "--profile", CHROME]
    )
    assert cli.main() == 0
    assert json.loads(capsys.readouterr().out)["total"] == 6
    monkeypatch.setattr(sys, "argv", ["jarvis-connect", "describe"])
    cli.main()
    assert "browser" in json.loads(capsys.readouterr().out)["sources"]


def test_reading_evidence(setup):
    c, cp, sp = setup
    c.bind([CHROME, SAFARI])
    c.sync()
    assert [x["signals"] for x in c.search(view="reading")] == [["research_url"]]
    with closing(sqlite3.connect(sp)) as db, db:
        db.execute(
            "insert into history_visits select 12,history_item,visit_time+86400,title,1,0,0,null from history_visits where id=1"
        )
    with closing(sqlite3.connect(cp)) as db, db:
        db.execute("update visits set visit_duration=60000000 where url=5")
    c.sync()
    r = c.search(view="reading")
    assert {x["signals"][0] for x in r} == {
        "multiple_days",
        "research_url",
        "visit_60s",
    }
    assert r[0]["longest_ms"] is None and r[0]["days"] == 2


@pytest.mark.parametrize("selected", [CHROME, SAFARI])
def test_first_bound_profile_denied_then_recovers(
    setup, monkeypatch, capsys, tmp_path, selected
):
    from pathlib import Path
    from types import SimpleNamespace

    from jarvis_connectors.jarvis import onboarding, reader

    engine, cp, sp = setup
    target = cp if selected == CHROME else sp
    original = target.read_bytes()
    root = tmp_path / "Jarvis"
    c = BrowserConnector(root / "browser", engine.library)
    monkeypatch.setattr(onboarding, "ROOT", root)
    monkeypatch.setattr(reader, "ROOT", root)
    monkeypatch.setitem(reader.READERS, "browser", lambda: c)
    before = onboarding.inventory("browser")
    assert selected in [row["id"] for row in before["rows"]]
    real_open = Path.open

    def no_read(path, *args, **kwargs):
        if path == target:
            raise PermissionError("private history URL")
        return real_open(path, *args, **kwargs)

    with monkeypatch.context() as deny:
        deny.setattr(Path, "open", no_read)
        with pytest.raises(Problem, match="history_permission"):
            c.probe(selected)
        request = {
            "source": "browser",
            "operation": "apply",
            "revision": before["revision"],
            "selected": [selected],
        }
        deny.setattr(
            sys,
            "stdin",
            SimpleNamespace(buffer=io.BytesIO(json.dumps(request).encode())),
        )
        assert onboarding.main() == 1
        assert json.loads(capsys.readouterr().out) == {
            "ok": False,
            "error": "browser_bound_permission",
        }
        status = c.status()
        assert status["selection"] == [selected]
        assert status["background"]["errors"] == {selected: "history_permission"}
        assert reader.one("browser") == {"ok": False, "error": "history_permission"}
    assert reader.one("browser") == {"ok": True}
    assert c.status()["background"]["verified"]
    assert target.read_bytes() == original


def test_unreadable_profile_metadata_surfaces_permission(setup, monkeypatch):
    from pathlib import Path

    c, _, _ = setup
    real_lstat = Path.lstat

    def denied(path, *args, **kwargs):
        if path.name in ("History.db", "History"):
            raise PermissionError("private")
        return real_lstat(path, *args, **kwargs)

    monkeypatch.setattr(Path, "lstat", denied)
    with pytest.raises(Problem, match="history_permission"):
        c.discover()
    with pytest.raises(Problem, match="history_permission"):
        c.probe(SAFARI)


def test_first_safari_sync_lock_is_retryable(setup, monkeypatch, tmp_path):
    from jarvis_connectors.jarvis import onboarding, reader

    engine, _, sp = setup
    root = tmp_path / "Jarvis"
    c = BrowserConnector(root / "browser", engine.library)
    monkeypatch.setattr(onboarding, "ROOT", root)
    monkeypatch.setitem(reader.READERS, "browser", lambda: c)
    revision = onboarding.inventory("browser")["revision"]
    with closing(sqlite3.connect(sp)) as lock:
        lock.execute("BEGIN EXCLUSIVE")
        with pytest.raises(Problem, match="busy_journal"):
            c.probe(SAFARI)
        with pytest.raises(RuntimeError, match="browser_bound_busy"):
            onboarding.apply("browser", {"selected": [SAFARI], "revision": revision})
        lock.rollback()
    assert c.status()["selection"] == [SAFARI]
    assert c.sync(background=True)["errors"] == {}
    assert c.status()["background"]["verified"]


def test_one_bad_title_does_not_discard_other_visits(setup):
    c, cp, _ = setup
    c.bind([CHROME])
    with closing(sqlite3.connect(cp)) as db, db:
        db.execute("UPDATE urls SET title=? WHERE id=1", (b"invalid title",))
    assert c.probe(CHROME)["total"] == 6
    report = c.sync(background=True)
    assert report["errors"] == {}
    assert report["results"][CHROME]["invalid"] == 2
    assert report["results"][CHROME]["retained"] == 1
