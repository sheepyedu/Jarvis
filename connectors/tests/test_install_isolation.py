"""No live Keychain or service access. Use two homes against the same fake Keychain."""

import json
import sqlite3

import pytest

from jarvis_connectors import auth
from jarvis_connectors.jarvis import onboarding
from jarvis_connectors.jarvis.vault import LEGACY, PROVIDERS, SERVICE, AppVault


class MemoryKeychain:
    def __init__(self):
        self.items = {}
        self.lookups = []
        self.fail = False

    def get_password(self, service, account):
        self.lookups.append((service, account))
        if self.fail:
            raise PermissionError("locked")
        return self.items.get((service, account))

    def set_password(self, service, account, data):
        assert service == SERVICE
        self.items[service, account] = data

    def delete_password(self, service, account):
        del self.items[service, account]


@pytest.mark.parametrize("kind", sorted(PROVIDERS))
def test_other_mac_never_adopts_a_key(kind, tmp_path):
    backend = MemoryKeychain()
    backend.items[LEGACY, kind + ":default"] = '{"token":"unexpected"}'
    a = AppVault(tmp_path / "mac-a" / "connectors", backend)
    b = AppVault(tmp_path / "用户 乙" / "connectors", backend)
    with pytest.raises(RuntimeError, match="not_connected"):
        a.load(kind, "default")
    assert not backend.lookups
    a.save(kind, "default", {"token": "first-canary"})
    backend.lookups.clear()
    with pytest.raises(RuntimeError, match="not_connected"):
        b.load(kind, "default")
    assert not backend.lookups
    b.save(kind, "default", {"token": "second-canary"})
    assert a.load(kind, "default")["token"] == "first-canary"
    assert b.load(kind, "default")["token"] == "second-canary"
    for f in tmp_path.rglob("*"):
        if f.is_file():
            assert b"canary" not in f.read_bytes()
    backend.fail = True
    with pytest.raises(PermissionError):
        b.save(kind, "default", {"token": "third-canary"})
    backend.fail = False
    assert b.load(kind, "default")["token"] == "second-canary"
    b.disconnect(kind, "default")
    with pytest.raises(RuntimeError, match="not_connected"):
        b.load(kind, "default")
    assert a.load(kind, "default")["token"] == "first-canary"


def test_previously_bound_profile_and_no_fallback_after_disconnect(tmp_path):
    backend = MemoryKeychain()
    backend.items[LEGACY, "gmail:default"] = '{"token":"previous"}'
    with sqlite3.connect(tmp_path / "records.sqlite3") as db:
        db.execute("create table state(source,account,last_ok)")
        db.execute("insert into state values('gmail:default','hash','ok')")
    vault = AppVault(tmp_path, backend)
    assert vault.load("gmail", "default") == {"token": "previous"}
    with pytest.raises(RuntimeError):
        vault.load("notion", "default")
    vault.save("gmail", "default", {"token": "new"})
    assert vault.load("gmail", "default") == {"token": "new"}
    assert (LEGACY, "gmail:default") in backend.items
    vault.disconnect("gmail", "default")
    with pytest.raises(RuntimeError):
        vault.load("gmail", "default")


def test_bad_bindings_fail_closed(tmp_path):
    backend = MemoryKeychain()
    vault = AppVault(tmp_path, backend)
    vault.folder.mkdir(mode=0o700)
    ref = vault.folder / "zoom:default.ref"
    ref.write_text("../not-a-binding")
    with pytest.raises(RuntimeError, match="invalid_binding"):
        vault.load("zoom", "default")
    ref.unlink()
    ref.symlink_to(tmp_path / "elsewhere")
    with pytest.raises(RuntimeError, match="invalid_binding"):
        vault.load("zoom", "default")
    assert not backend.lookups


def test_token_setup_on_two_macs(tmp_path, monkeypatch):
    from jarvis_connectors import core
    from jarvis_connectors.feishu import FeishuConnector
    from jarvis_connectors.feishu.transport import UserTokenHTTP
    from jarvis_connectors.github import GitHubConnector
    from jarvis_connectors.notion import Notion

    backend = MemoryKeychain()
    monkeypatch.setattr(
        GitHubConnector, "probe", lambda self: {"id": self.api.transport.provider()}
    )
    monkeypatch.setattr(
        UserTokenHTTP,
        "identity",
        lambda self: (self.app_id, self.provider(), "fixture"),
    )
    monkeypatch.setattr(Notion, "identity", lambda self: "fixture")
    for n in (1, 2):
        root = tmp_path / str(n)
        root.mkdir()
        monkeypatch.setattr(onboarding, "ROOT", root)
        from types import SimpleNamespace

        monkeypatch.setattr(
            core, "Store", lambda: SimpleNamespace(check_account=lambda *a: None)
        )
        monkeypatch.setattr(auth, "_vault", AppVault(root / "connectors", backend))
        for k in ("github", "feishu", "notion"):
            secret = f"fixture-{n}-{k}"
            response = onboarding.handle(
                {
                    "operation": "token",
                    "source": k,
                    "secret": secret,
                    "account": "cli_demo",
                }
            )
            assert not response and secret not in json.dumps(response)
            assert auth.load(k, "default")["token"] == secret
        assert (
            GitHubConnector(home=root / "github").api.transport.provider()
            == f"fixture-{n}-github"
        )
        assert (
            FeishuConnector(home=root / "feishu").transport.provider()
            == f"fixture-{n}-feishu"
        )
