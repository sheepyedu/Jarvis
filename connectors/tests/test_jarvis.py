"""Exercise the shared connector without launching an app, asking TCC or reading the host's history."""

import json
import plistlib
import sqlite3
import subprocess
import sys
from contextlib import closing
from pathlib import Path
from zipfile import ZipFile

import pytest

from jarvis_connectors.jarvis import SOURCES, parser, reader, service


def dispatch(*args):
    return service.dispatch(parser().parse_args(args), list(args))


@pytest.fixture
def isolated(tmp_path, monkeypatch):
    root = tmp_path / "Jarvis"
    app = tmp_path / "MemoraX Work.app"
    app.mkdir()
    monkeypatch.setattr(service, "ROOT", root)
    monkeypatch.setattr(reader, "ROOT", root)
    monkeypatch.setattr(service, "APP", app)
    monkeypatch.setattr(
        service, "AGENT", tmp_path / "agents" / (service.LABEL + ".plist")
    )

    def forbidden(*args, **kwargs):
        pytest.fail("Unexpected app, system or data access")

    monkeypatch.setattr(reader, "READERS", {})
    monkeypatch.setattr(reader, "mac_run", forbidden)
    monkeypatch.setattr(service.subprocess, "run", forbidden)
    monkeypatch.setattr(service, "verify", lambda p: None if p == app else forbidden())
    jobs = set()

    def launch(action, domain, *args):
        if action == "bootstrap":
            assert domain == service.DOMAIN and args == (str(service.AGENT),)
            jobs.add(service.DOMAIN + "/" + service.LABEL)
            return True
        if action == "bootout":
            jobs.remove(domain)
            return True
        assert action == "print"
        return domain in jobs

    monkeypatch.setattr(service, "launch", launch)
    return jobs


@pytest.mark.parametrize(
    ("command", "signed"),
    [
        ("deploy", False),
        ("deploy --include wechat", False),
        ("batch usage", False),
        ("batch", True),
        ("batch messages wechat", True),
        ("wechat sync", True),
        ("browser bind --include chrome:Default --command run", True),
        ("browser sync --profile chrome:Default", True),
        ("usage sync --profile other", True),
        ("messages bind --all --include one", True),
        ("whatsapp bind", True),
        ("messages resume-manual", True),
        ("messages purge --confirm", True),
        ("usage now", True),
        ("status", True),
        ("self-check --script ./external.py", True),
    ],
)
def test_action_allowlist(command, signed):
    with pytest.raises(SystemExit) as exc:
        parser(reader=signed).parse_args(command.split())
    assert exc.value.code == 2


def test_packaged_reader_uses_only_synthetic_home(tmp_path):
    archive = tmp_path / "reader.pyz"
    service.archive(archive)
    with ZipFile(archive) as contents:
        assert "jarvis_connectors/jarvis/reader.py" in contents.namelist()
        assert all(
            "wechat" not in name and "service.py" not in name
            for name in contents.namelist()
        )

    def run(*args, code=0):
        # Use the same isolated flags as Helper.swift and a completely synthetic profile.
        result = subprocess.run(
            [sys.executable, "-I", "-S", "-B", str(archive), *args],
            cwd=tmp_path,
            env={"HOME": str(tmp_path), "PATH": "/usr/bin:/bin", "LC_ALL": "C"},
            capture_output=True,
            check=False,
            timeout=15,
        )
        assert result.returncode == code, result.stderr
        return json.loads(result.stdout)

    assert run("self-check")["result"]["supported"] == [
        "messages",
        "whatsapp",
        "browser",
        "usage",
        "calendar",
    ]
    assert not (tmp_path / "Library").exists()
    source = tmp_path / "Library/Safari/History.db"
    source.parent.mkdir(parents=True)
    with closing(sqlite3.connect(source)) as db:
        db.executescript("""
            CREATE TABLE history_items(id INTEGER PRIMARY KEY, url);
            CREATE TABLE history_visits(id INTEGER PRIMARY KEY, history_item, visit_time REAL, title);
            INSERT INTO history_items VALUES(1,'https://example.org/page?private=true');
            INSERT INTO history_visits VALUES(1,1,800000001,'Test page');
        """)
    original = source.read_bytes()
    assert run("browser", "discover")["result"] == ["safari:Default"]
    assert (
        run("browser", "probe", "--profile", "safari:Default")["result"]["total"] == 1
    )
    assert run("browser", "sync", code=1)["error"] == "not_bound"
    assert run("browser", "bind", "--include", "safari:Default")["ok"]
    receipt = run("batch", "browser", "messages", "whatsapp", code=1)
    assert receipt["sources"] == {
        "browser": {"ok": True},
        "messages": {"ok": False, "error": "not_bound"},
        "whatsapp": {"ok": False, "error": "not_bound"},
    }
    home = tmp_path / "Library/Application Support/Jarvis"
    assert json.loads((home / "jarvis/background.json").read_text()) == receipt
    assert not (home / "connectors/records.sqlite3").exists()
    assert not (home / "wechat").exists()
    assert source.read_bytes() == original
    with closing(
        sqlite3.connect(
            (home / "browser/visits.sqlite3").as_uri() + "?mode=ro", uri=True
        )
    ) as db:
        assert db.execute("select title from visits").fetchall() == [("Test page",)]

    history = tmp_path / "Library/Application Support/Knowledge/knowledgeC.db"
    history.parent.mkdir()
    with closing(sqlite3.connect(history)) as db:
        db.executescript("""
            CREATE TABLE ZOBJECT (ZUUID,ZVALUESTRING,ZSTARTDATE,ZENDDATE,ZSTREAMNAME,ZSOURCE,ZVALUEINTEGER);
            INSERT INTO ZOBJECT VALUES ('id1','com.example.notes',800000010,800000020,'/app/usage',NULL,1);
            INSERT INTO ZOBJECT VALUES ('id2','com.example.private',800000030,800000040,'/app/usage',NULL,1);
        """)
    before = history.read_bytes()
    assert run("usage", "probe")["result"]["available"] == 2
    snapshot = run(
        "usage",
        "sync",
        "--start",
        "2026-05-01",
        "--end",
        "2026-06-01",
        "--exclude",
        "com.example.private",
    )["result"]
    assert snapshot["source"] == "usage:default" and snapshot["records"] == 1
    assert history.read_bytes() == before


def test_batch_limits_report_and_retries_no_duplicate(isolated, monkeypatch):
    attempts = []

    def fake(args):
        attempts.append(args.source)
        if args.source == "messages":
            raise RuntimeError("private /tmp/secret")
        if args.source == "whatsapp":
            return {"paused": True}
        if args.source == "browser":
            return {"errors": {"profile": "private"}}
        return {"data": "private"}

    monkeypatch.setattr(reader, "run", fake)
    result = reader.batch([*SOURCES, "usage"])
    assert attempts == list(SOURCES)
    assert not result["ok"] and result["sources"] == {
        "messages": {"ok": False, "error": "RuntimeError"},
        "whatsapp": {"ok": False, "error": "paused"},
        "browser": {"ok": False, "error": "profile_failure"},
        "usage": {"ok": True},
        "calendar": {"ok": True},
    }
    report = reader.ROOT / "jarvis/background.json"
    assert "private" not in report.read_text()
    assert report.stat().st_mode & 0o777 == 0o600


def test_explicit_migration_deploy_and_pause(isolated):
    assert set(SOURCES) == {"messages", "whatsapp", "browser", "usage", "calendar"}
    assert dispatch("status")["scheduled"] == []
    with pytest.raises(RuntimeError, match="bind_first"):
        service.deploy(["messages"])
    old = service.AGENT.parent / "local.jarvis.messages.sync.plist"
    old.parent.mkdir()
    old.touch()
    with pytest.raises(RuntimeError, match="pause_legacy_first"):
        dispatch("messages", "bind", "--all")
    with pytest.raises(RuntimeError, match="pause_legacy_first"):
        dispatch("messages", "resume-manual")
    old.unlink()
    folder = service.ROOT / "messages"
    folder.mkdir(parents=True)
    (folder / "settings.json").write_text("{}")
    (folder / "paused").touch()
    with pytest.raises(RuntimeError, match="resume_manual_first"):
        service.deploy(["messages"])
    assert not service.AGENT.exists()
    dispatch("messages", "resume-manual")
    assert not (folder / "paused").exists()
    assert not isolated
    assert dispatch(
        "deploy", "--include", "usage", "--include", "messages", "--include", "usage"
    ) == {"interval": 1200, "scheduled": ["usage", "messages"]}
    job = plistlib.loads(service.AGENT.read_bytes())
    assert job["ProgramArguments"] == [
        str(service.APP / "Contents/MacOS/MemoraX Work"),
        "--connector",
        "timed",
        "usage",
        "messages",
    ]
    assert job["StartInterval"] == 60
    assert service.AGENT.stat().st_mode & 0o777 == 0o600
    assert dispatch("status")["loaded"]
    with pytest.raises(RuntimeError, match="pause_before_replacing_schedule"):
        service.deploy(["usage"])
    with pytest.raises(RuntimeError, match="pause_before_replacing_schedule"):
        dispatch("messages", "bind", "--all")
    assert dispatch("pause") == {"scheduled": []}
    assert not isolated and not service.AGENT.exists()
    assert (folder / "settings.json").exists()


def test_do_not_replace_altered_jobs_or_leave_failed_plist(isolated, monkeypatch):
    monkeypatch.setattr(service, "launch", lambda *args: False)
    with pytest.raises(RuntimeError, match="schedule_failed"):
        service.deploy(["usage"])
    assert not service.AGENT.exists()
    job = service.plan(["usage"])
    job["ProgramArguments"][0] = "/bin/false"
    service.AGENT.write_bytes(plistlib.dumps(job))
    with pytest.raises(RuntimeError, match="unknown_job"):
        service.pause()
    assert service.AGENT.exists()


@pytest.mark.parametrize("mode", ["timed", "batch", "open"])
def test_upgrade_previous_name_in_same_directory_only(isolated, mode):
    service.AGENT.parent.mkdir()
    members = ["browser", "messages"]
    job = service.plan(members)
    previous = service.APP.with_name("Jarvis.app")
    if mode == "open":
        job["ProgramArguments"] = [
            *service.LEGACY_OPEN, str(previous), "--args", "--connector", "batch", *members
        ]
    else:
        job["ProgramArguments"] = [
            str(previous / "Contents/MacOS/Jarvis"), "--connector", mode, *members
        ]
    if mode != "timed":
        job["StartInterval"] = 1200
    args = job["ProgramArguments"]
    index = 2 if mode == "open" else 0
    old_path = args[index]
    args[index] = "/another" + old_path
    service.AGENT.write_bytes(plistlib.dumps(job))
    with pytest.raises(RuntimeError, match="unknown_job"):
        service.upgrade_schedule()
    args[index] = old_path
    service.AGENT.write_bytes(plistlib.dumps(job))
    isolated.add(service.DOMAIN + "/" + service.LABEL)
    assert service.upgrade_schedule() == {"changed": True, "scheduled": members}
    assert plistlib.loads(service.AGENT.read_bytes()) == service.plan(members)


def test_literal_arguments_and_required_receipt(isolated, monkeypatch):
    supplied = ["messages", "bind", "--include", "an id; $(other command)"]

    def capture(args, **kwargs):
        assert not kwargs.get("shell")
        assert args == [
            str(service.APP / "Contents/MacOS/MemoraX Work"),
            "--connector",
            *supplied,
        ]
        return service.subprocess.CompletedProcess(
            args, 0, b'{"ok":true,"result":{"selected":1}}'
        )

    monkeypatch.setattr(service.subprocess, "run", capture)
    assert service.invoke(supplied, path=service.APP) == {"selected": 1}
    monkeypatch.setattr(
        service.subprocess,
        "run",
        lambda *args, **kwargs: service.subprocess.CompletedProcess(args, 0, b""),
    )
    with pytest.raises(RuntimeError, match="no_reader_receipt"):
        service.invoke(supplied, path=service.APP)


@pytest.mark.parametrize("stage", ["success", "read_failure", "bootstrap_failure"])
def test_migrate_shared_schedule_or_restore(tmp_path, monkeypatch, stage):
    """Only a successful probe of all prior jobs can replace their definitions."""
    from jarvis_connectors.jarvis import migration as mig

    root = tmp_path / "data"
    old = tmp_path / "agents" / "old.plist"
    old.parent.mkdir()
    old.write_bytes(b"original")
    old_label = "gui/71/old"
    current = old.parent / "current.plist"
    for m in [service, mig]:
        monkeypatch.setattr(m, "ROOT", root)
        monkeypatch.setattr(m, "AGENT", current)
    monkeypatch.setattr(service, "APP", tmp_path / "MemoraX Work.app")
    service.APP.mkdir()
    (root / "messages").mkdir(parents=True)
    (root / "messages/settings.json").write_bytes(b"{}")
    monkeypatch.setattr(service, "verify", lambda _: None)
    monkeypatch.setattr(service, "DOMAIN", "gui/71")
    monkeypatch.setattr(mig, "inspect", lambda _: (old, b"original", old_label))
    jobs = {old_label}
    monkeypatch.setattr(
        service, "legacy", lambda name: name == "messages" and old.exists()
    )

    def invoke(args):
        assert args == ["batch", "messages"] and old.exists()
        return {"ok": stage != "read_failure", "sources": {"messages": {"ok": True}}}

    monkeypatch.setattr(service, "invoke", invoke)

    def launch(cmd, label, *args):
        if cmd == "print":
            return label in jobs
        if cmd == "bootout":
            jobs.remove(label)
        if cmd == "bootstrap":
            if args[0] == str(current) and stage == "bootstrap_failure":
                return False
            jobs.add(
                old_label
                if args[0] == str(old)
                else service.DOMAIN + "/" + service.LABEL
            )
        return True

    monkeypatch.setattr(service, "launch", launch)
    if stage == "success":
        result = mig.migrate()
        assert result["migrated"] == ["messages"]
        assert jobs == {"gui/71/" + service.LABEL} and not old.exists()
        assert (Path(result["backup"]) / old.name).read_bytes() == b"original"
        assert service.scheduled() == ["messages"]
        assert mig.migrate()["migrated"] == []
    else:
        with pytest.raises(RuntimeError):
            mig.migrate()
        assert (
            old.read_bytes() == b"original"
            and jobs == {old_label}
            and not current.exists()
        )


@pytest.mark.parametrize("failure", [False, True])
def test_upgrade_hidden_schedule_preserves_members_or_rolls_back(
    isolated, monkeypatch, failure
):
    service.AGENT.parent.mkdir()
    old = service.plan(["browser", "messages"])
    old["StartInterval"] = 1200
    old["ProgramArguments"] = [
        *service.LEGACY_OPEN,
        str(service.APP),
        "--args",
        "--connector",
        "batch",
        "browser",
        "messages",
    ]
    before = plistlib.dumps(old)
    service.AGENT.write_bytes(before)
    service.launch("bootstrap", service.DOMAIN, str(service.AGENT))
    if failure:
        invoke = service.launch

        def reject_once(action, *a):
            if action == "bootstrap" and service.AGENT.read_bytes() != before:
                return False
            return invoke(action, *a)

        monkeypatch.setattr(service, "launch", reject_once)
        with pytest.raises(RuntimeError, match="schedule_failed"):
            dispatch("upgrade-schedule")
        assert service.AGENT.read_bytes() == before
    else:
        assert dispatch("upgrade-schedule") == {
            "changed": True,
            "scheduled": ["browser", "messages"],
        }
        assert dispatch("upgrade-schedule") == {"changed": False}
        assert plistlib.loads(service.AGENT.read_bytes()) == service.plan(
            ["browser", "messages"]
        )
    assert service.scheduled() == ["browser", "messages"]
    assert isolated
