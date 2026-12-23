"""Read-only and migration checks using synthetic mail and an in-memory Keychain."""

import json
import sys
from types import SimpleNamespace
from unittest.mock import MagicMock

import pytest

from jarvis_connectors import auth, cli
from jarvis_connectors.core import Store, digest
from jarvis_connectors.mail import Imap
from tools import migrate_legacy_imap as migrate


def test_one_imap_catalog(monkeypatch):
    sources = cli.run(SimpleNamespace(op="describe"))["sources"]
    assert "ncepu" not in sources
    assert {k for k, v in sources.items() if v.get("auth") == "imap_tls_login"} == {
        "imap"
    }
    for args in (
        ["login", "ncepu"],
        ["login", "imap"],
        ["login", "imap", "--form", "--host", "imap.test", "--user", "a"],
    ):
        monkeypatch.setattr(sys, "argv", ["jarvis-connect", *args])
        with pytest.raises(SystemExit):
            cli.args()


@pytest.mark.parametrize(
    "value",
    [
        {"host": "https://example.test/"},
        {"host": "imap.test:993"},
        {"host": "bad\nhost"},
        {"user": "a\nb"},
        {"user": ""},
        {"user": " Alice"},
        {"password": "\n"},
        {"password": ""},
        {"port": -1},
        {"port": 65536},
        {"folder": "News\n"},
        {"folder": "中文"},
    ],
)
def test_invalid_fields(value):
    defaults = {"host": "imap.test", "user": "alice", "password": "test"}
    with pytest.raises(RuntimeError, match="imap_"):
        Imap(**(defaults | value))


@pytest.mark.parametrize(
    "user,login",
    [("a@ncepu.edu.cn", "a@ncepu.edu.cn"), ("a b", '"a b"'), ('a"b', '"a\\"b"')],
)
def test_imap_login_readonly_and_empty_mailbox(user, login, monkeypatch):
    server = MagicMock()
    factory = MagicMock()
    factory.return_value.__enter__.return_value = server
    monkeypatch.setattr("jarvis_connectors.mail._VerifiedIMAP", factory)
    server.login.return_value = server.select.return_value = ("OK", [])
    server.response.return_value = ("UIDVALIDITY", [b"10"])
    server.uid.return_value = ("OK", [b""])
    client = Imap("imap.test", user, "a b", folder='Archive "2026"')
    assert list(client.items(1, {})) == []
    assert factory.call_args.kwargs["ssl_context"].check_hostname
    server.login.assert_called_once_with(login, "a b")
    server.select.assert_called_once_with('"Archive \\"2026\\""', readonly=True)
    server.uid.assert_called_once_with("SEARCH", None, "ALL")


@pytest.fixture
def fixture_box(tmp_path, monkeypatch):
    store = Store(tmp_path)
    monkeypatch.setattr(cli, "Store", lambda: store)
    monkeypatch.setattr(migrate, "Store", lambda: store)
    box = {}
    monkeypatch.setattr(auth.keyring, "get_password", lambda service, k: box.get(k))
    monkeypatch.setattr(
        auth.keyring, "set_password", lambda service, k, v: box.__setitem__(k, v)
    )
    monkeypatch.setattr(
        "jarvis_connectors.mail._VerifiedIMAP", lambda *a, **kw: pytest.fail("unexpected network access")
    )
    return store, box


def test_failed_login_preserves_credentials(fixture_box, monkeypatch):
    _, box = fixture_box
    box["imap:default"] = "old"
    monkeypatch.setattr(
        sys,
        "argv",
        ["jarvis-connect", "login", "imap", "--host", "imap.test", "--user", "a"],
    )
    monkeypatch.setattr(cli.getpass, "getpass", lambda msg: "secret")
    monkeypatch.setattr(
        Imap, "items", MagicMock(side_effect=RuntimeError("imap_failed"))
    )
    with pytest.raises(RuntimeError, match="imap_failed"):
        cli.run(cli.args())
    assert box["imap:default"] == "old"


def seed(store, box):
    box["ncepu:default"] = json.dumps(
        {"user": "test@ncepu.edu.cn", "password": "secret"}
    )
    with store.open() as db:
        db.execute(
            "INSERT INTO state VALUES (?,?,?,NULL,3)",
            (
                "ncepu:default",
                digest("test@ncepu.edu.cn@imap.ncepu.edu.cn:993/INBOX"),
                "2026-01-02",
            ),
        )
        db.execute(
            "INSERT INTO records VALUES('ncepu:default','8:1','stamp',?)",
            (json.dumps({"title": "local-only"}),),
        )


def test_migration_is_local_opt_in_and_preserves_legacy(fixture_box, capsys):
    store, box = fixture_box
    seed(store, box)
    with pytest.raises(SystemExit):
        migrate.main([])
    assert set(box) == {"ncepu:default"}
    assert not cli.run(SimpleNamespace(op="status"))
    assert migrate.main(["--confirm"]) == 0
    target = cli.connect("imap")
    assert (
        target.host == "imap.ncepu.edu.cn"
        and target.port == 993
        and target.folder == "INBOX"
    )
    assert target.context.check_hostname
    assert set(box) == {"ncepu:default", "imap:default"}
    assert [r["source"] for r in cli.run(SimpleNamespace(op="status"))] == [
        "imap:default"
    ]
    assert len(store.status()) == 2
    assert next(store.search("imap:default", record_id="8:1"))["title"] == "local-only"
    result = capsys.readouterr()
    for secret in ("test@ncepu.edu.cn", "secret", "local-only"):
        assert secret not in result.err + result.out


@pytest.mark.parametrize(
    "occupied", ["account", "cache", "credentials", "broken-keychain"]
)
def test_no_overwrite_or_partial_data(fixture_box, monkeypatch, occupied):
    store, box = fixture_box
    seed(store, box)
    if occupied == "credentials":
        box["imap:default"] = "existing"
    elif occupied == "broken-keychain":
        monkeypatch.setattr(
            auth, "save", MagicMock(side_effect=ValueError("failed_save"))
        )
    else:
        with store.open() as db:
            if occupied == "account":
                db.execute("UPDATE state SET account='different'")
            else:
                db.execute("INSERT INTO state(source) VALUES ('imap:default')")
    before = dict(box), store.status()
    assert migrate.main(["--confirm"]) == 1
    assert (box, store.status()) == before
    assert not list(store.search("imap:default"))
