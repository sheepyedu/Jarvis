"""Setup tests use synthetic identities. Never sign in or change the user's schedule."""

import io
import json
import sys
from types import SimpleNamespace

import pytest

from jarvis_connectors import auth
from jarvis_connectors.jarvis import onboarding as setup
from jarvis_connectors.jarvis import reader


@pytest.fixture(autouse=True)
def isolate(tmp_path, monkeypatch):
    monkeypatch.setattr(setup, "ROOT", tmp_path)

    def unexpected(*a, **k):
        pytest.fail("Real credential service or schedule requested")

    for name in ["save", "load", "disconnect"]:
        monkeypatch.setattr(auth, name, unexpected)
    for name in ["scheduled", "deploy", "pause", "launch"]:
        monkeypatch.setattr(setup.service, name, unexpected)


@pytest.mark.parametrize(
    "binding, expected, dynamic",
    [
        (None, [], False),
        ({"include": [], "exclude": []}, [], False),
        ({"app": "a", "user": "u", "include": [], "exclude": ["one"]}, ["two"], True),
        ({"app": "a", "user": "u", "include": ["one"], "exclude": []}, ["one"], False),
        ({"app": "a", "user": "u", "include": [], "exclude": [], "scope": "selected"}, [], False),
        ({"app": "a", "user": "u", "include": [], "exclude": [], "scope": "all"}, ["one", "two"], True),
    ],
)
def test_feishu_inventory_legacy_scope(monkeypatch, tmp_path, binding, expected, dynamic):
    from jarvis_connectors.feishu import FeishuConnector

    inventory = {
        "app": "a", "user": "u", "name": "Example",
        "chats": [{"chat_id": n, "name": "Chat"} for n in ("one", "two")],
    }
    # Keep the constructor away from the user's real token-mode marker.
    import jarvis_connectors.feishu as feishu

    monkeypatch.setattr(FeishuConnector, "discover", lambda self: inventory)
    monkeypatch.setattr(feishu, "FeishuConnector", lambda: FeishuConnector(home=tmp_path / "feishu"))
    cfg = tmp_path / "feishu" / "settings.json"
    if binding is not None:
        cfg.parent.mkdir()
        cfg.write_text(json.dumps(binding))
    choices = setup.inventory("feishu")
    assert choices["selected"] == expected
    assert choices["dynamic"] is dynamic
    assert (json.loads(cfg.read_text()) if cfg.exists() else None) == binding


def test_choice_and_stale_identity(monkeypatch, tmp_path):
    called = []
    source = SimpleNamespace(
        identity=lambda: "a",
        discover=lambda: [
            {"chat_id": "one", "chat": "Test"},
            {"chat_id": "two", "chat": "Test"},
        ],
        bind=lambda **kw: called.append(kw),
        sync=dict,
    )
    monkeypatch.setitem(reader.READERS, "messages", lambda: source)
    (tmp_path / "messages").mkdir()
    cfg = tmp_path / "messages/settings.json"
    cfg.write_text('{"all":true,"exclude":["one"]}')
    before = setup.inventory("messages")
    assert before["selected"] == ["two"] and before["dynamic"]
    d = {"selected": ["two"], "revision": before["revision"]}
    source.identity = lambda: "b"
    with pytest.raises(RuntimeError, match="stale"):
        setup.apply("messages", d)
    assert not called
    source.identity = lambda: "a"
    setup.apply("messages", d)
    assert called == [{"include": ["two"], "exclude": []}]
    cfg.write_text('{"include":["missing"]}')
    with pytest.raises(RuntimeError, match="missing_scope"):
        setup.inventory("messages")


def test_bad_auth_is_not_printed(monkeypatch, capsys):
    def reject(*a):
        print("secret fixture")
        raise RuntimeError("secret fixture")

    monkeypatch.setattr(auth, "save_notion", reject)
    monkeypatch.setattr(
        sys,
        "stdin",
        SimpleNamespace(
            buffer=io.BytesIO(
                b'{"source":"notion","operation":"token","secret":"sensitive"}'
            )
        ),
    )
    assert setup.main() == 1
    out = capsys.readouterr()
    assert not out.err and json.loads(out.out) == {"ok": False, "error": "RuntimeError"}


def test_schedule_rollback(monkeypatch):
    calls = []

    def deploy(members):
        calls.append(members)
        if members == ["usage"]:
            raise RuntimeError("schedule_failed")

    monkeypatch.setattr(setup.service, "pause", lambda: calls.append("pause"))
    monkeypatch.setattr(setup.service, "preflight", setup.service.plan)
    monkeypatch.setattr(setup.service, "deploy", deploy)
    with pytest.raises(RuntimeError, match="invalid_selection"):
        setup.schedule(["browser"], ["invalid"])
    assert not calls
    with pytest.raises(RuntimeError, match="schedule_failed"):
        setup.schedule(["browser"], ["usage"])
    assert calls == ["pause", ["usage"], ["browser"]]


@pytest.mark.parametrize(
    "source,operation",
    [
        ("messages", "purge"),
        ("wechat", "inventory"),
        ("zoom", "exec"),
        ("gmail", "bind"),
        ("github", "google"),
        ("local_agents", "apply"),
    ],
)
def test_reject(source, operation):
    with pytest.raises(RuntimeError, match="invalid_request"):
        setup.handle({"source": source, "operation": operation})


def test_calendar(monkeypatch):
    from jarvis_connectors.mac import commands, native

    monkeypatch.setattr(setup, "settings", lambda _: {"include": ["*"]})
    monkeypatch.setattr(
        native, "calendar", lambda op: {"calendars": [{"id": "c1", "name": "demo"}]}
    )
    calls = []
    monkeypatch.setattr(
        commands, "run", lambda s, args: calls.append((s, args.include))
    )
    view = setup.inventory("calendar")
    assert view["selected"] == ["c1"]
    setup.apply("calendar", {"selected": ["c1"], "revision": view["revision"]})
    assert calls == [("calendar", ["c1"])]


@pytest.mark.parametrize("kind", ["github", "feishu"])
def test_token_transport(kind, monkeypatch, tmp_path):
    from jarvis_connectors.feishu import FeishuConnector
    from jarvis_connectors.feishu.transport import UserTokenHTTP
    from jarvis_connectors.github import GitHubConnector

    monkeypatch.setattr(GitHubConnector, "probe", lambda _: {"id": "synthetic"})
    monkeypatch.setattr(
        UserTokenHTTP, "identity", lambda _: ("cli_demo", "test", "Test")
    )
    saved = {}
    monkeypatch.setattr(auth, "save", lambda k, p, d: saved.update(d))
    monkeypatch.setattr(auth, "load", lambda k, p: saved)
    setup.handle(
        {"source": kind, "operation": "token", "account": "cli_demo", "secret": "demo"}
    )
    folder = tmp_path / kind
    assert (folder / "use-token").exists()
    if kind == "github":
        assert GitHubConnector(home=folder).api.transport.provider() == "demo"
    else:
        assert FeishuConnector(home=folder).transport.provider() == "demo"
    setup.handle({"source": kind, "operation": "cli"})
    assert not (folder / "use-token").exists()


def test_gmail_oauth_validation(monkeypatch, tmp_path):
    valid = tmp_path / "client.json"
    calls = []
    monkeypatch.setattr(
        auth, "gmail_login", lambda path, profile: calls.append((path, profile))
    )
    valid.write_text('{"web":{}}')
    d = {"source": "gmail", "operation": "google", "path": str(valid)}
    with pytest.raises(RuntimeError, match="invalid_client"):
        setup.handle(d)
    assert not calls
    valid.write_text(
        '{"installed":{"client_id":"demo.apps.googleusercontent.com","client_secret":"dummy"}}'
    )
    setup.handle(d)
    assert calls == [(valid, "default")]


def test_zoom(monkeypatch):
    from jarvis_connectors.zoom import __main__ as zoom

    calls = []
    monkeypatch.setattr(zoom, "run", lambda a: calls.append((a.days, a.chat)))
    setup.handle({"source": "zoom", "operation": "sync", "days": 12, "chat": True})
    assert calls == [(12, True)]
    with pytest.raises(RuntimeError):
        setup.handle({"source": "zoom", "operation": "sync", "days": 0, "chat": False})


def test_preflight_before_touching_schedule(monkeypatch):
    def reject(_):
        raise RuntimeError("bind_first")

    monkeypatch.setattr(setup.service, "preflight", reject)
    with pytest.raises(RuntimeError, match="bind_first"):
        setup.schedule(["usage"], ["messages"])


def test_legacy_plan_expands_only_for_display(monkeypatch):
    previous = ["local_agents", "messages"]
    monkeypatch.setattr(setup.service, "scheduled", lambda: previous)
    view = setup.inventory("jarvis")
    assert set(view["selected"]) == {"orca", "claude", "antigravity", "messages"}
    assert previous == ["local_agents", "messages"]
    assert "local_agents" not in [r["id"] for r in view["rows"]]
    work = []
    monkeypatch.setattr(setup, "schedule", lambda old, new: work.append((old, new)))
    setup.apply("jarvis", {"selected": ["claude"], "revision": view["revision"]})
    assert work == [(previous, ["claude"])]


@pytest.mark.parametrize("kind", ["zoom", "tencent-meeting"])
def test_explicit_local_recording_folder_change_is_scoped(tmp_path, kind):
    from jarvis_connectors.core import Store, digest

    first = tmp_path / "local"
    second = tmp_path / "new"
    first.mkdir()
    second.mkdir()
    req = {"operation": "folder", "source": kind}
    setup.handle(dict(req, path=str(first)))
    db = Store(tmp_path / "connectors")
    old = setup._RecordingFolderStore(kind, first)
    change = setup._RecordingFolderStore(kind, second)
    assert old.original == digest(old.target)
    with pytest.raises(RuntimeError, match="account_changed"):
        db.check_account(old.name, change.target)
    with pytest.raises(RuntimeError, match="account_changed"):
        change.check_account("zoom:default", change.target)
    with pytest.raises(RuntimeError, match="account_changed"):
        change.check_account(old.name, "other")
    link = tmp_path / "link"
    link.symlink_to(second)
    with pytest.raises((RuntimeError, ValueError)):
        setup.handle(dict(req, path=str(link)))
    assert db.check_account(old.name, old.target) == old.original
    if kind == "tencent-meeting":
        damaged = second / "bad.mp4"
        damaged.write_bytes(b"invalid")
        with pytest.raises(RuntimeError, match="invalid_mp4"):
            setup.handle(dict(req, path=str(second)))
        assert db.check_account(old.name, old.target) == old.original
        damaged.unlink()
    setup.handle(dict(req, path=str(second)))
    assert db.check_account(old.name, change.target) == digest(change.target)
    with pytest.raises(RuntimeError, match="account_changed"):
        old.check_account(old.name, old.target)
    setup.handle(dict(req, path=str(first)))
    assert db.check_account(old.name, old.target) == old.original


def range_reply(monkeypatch, capsys, source):
    request = json.dumps({"source": source, "operation": "inventory"}).encode()
    monkeypatch.setattr(sys, "stdin", SimpleNamespace(buffer=io.BytesIO(request)))
    assert setup.main() == 1
    data = json.loads(capsys.readouterr().out)
    assert set(data) == {"ok", "error"} and data["ok"] is False
    return data["error"]


@pytest.mark.parametrize("source", ["messages", "whatsapp"])
def test_inventory_distinguishes_missing_schema_and_unavailable(
    tmp_path, monkeypatch, capsys, source
):
    path = tmp_path / "private-chat-name.db"
    client = reader.READERS[source](home=tmp_path / source, source=path)
    monkeypatch.setitem(reader.READERS, source, lambda: client)
    assert range_reply(monkeypatch, capsys, source) == source + "_missing"
    assert not path.exists()
    path.touch()
    assert range_reply(monkeypatch, capsys, source) == "unsupported_schema"

    def denied():
        raise PermissionError("private")

    monkeypatch.setattr(client, "identity", denied)
    assert range_reply(monkeypatch, capsys, source) == "local_permission"

    def unavailable():
        raise reader.Problem(source + "_unavailable")

    monkeypatch.setattr(client, "identity", unavailable)
    assert range_reply(monkeypatch, capsys, source) == source + "_unavailable"

    def blocked():
        e = setup.sqlite3.OperationalError("private.db")
        e.sqlite_errorcode = setup.sqlite3.SQLITE_BUSY
        raise e

    monkeypatch.setattr(client, "identity", blocked)
    assert range_reply(monkeypatch, capsys, source) == "sync_busy"

    def unsafe():
        raise reader.Problem(source + "_unavailable private.db")

    monkeypatch.setattr(client, "identity", unsafe)
    assert range_reply(monkeypatch, capsys, source) == "Problem"


@pytest.mark.parametrize(
    "status", ["denied", "restricted", "not_determined", "write_only", "unexpected"]
)
def test_calendar_inventory_denial(monkeypatch, capsys, status):
    from jarvis_connectors.mac import native

    monkeypatch.setattr(native, "calendar", lambda *args: {"authorization": status})
    expected = status if status != "unexpected" else "unavailable"
    assert range_reply(monkeypatch, capsys, "calendar") == "calendar_" + expected
