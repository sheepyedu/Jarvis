"""Provider profiles in fresh processes. Only synthetic data, no real credential access."""

import json
import os
import subprocess
import sys
from pathlib import Path

import pytest

from jarvis_connectors import accounts
from jarvis_connectors.jarvis import onboarding, reader, service, timing

PKG = Path(__file__).resolve().parents[1]
KINDS = ("notion", "gmail", "github", "feishu")
SCRIPT = """
import os, sys, json
from pathlib import Path
sys.path.insert(0, sys.argv[1])
from jarvis_connectors import accounts
kind, slot, op = sys.argv[2:]
name = f'account-{kind}-{slot}'
if slot != '1':
    assert accounts.select([name, '--setup'])
from jarvis_connectors import auth, core
from jarvis_connectors.feishu.transport import DEFAULT_HOME
from jarvis_connectors.github.engine import HOME
from jarvis_connectors.jarvis import ROOT, onboarding
from jarvis_connectors.jarvis.vault import AppVault, SERVICE
expected = Path.home() / 'Library/Application Support/Jarvis'
if slot != '1':
    expected = expected / 'Accounts' / name
assert expected == ROOT == core.ROOT.parent == HOME.parent == DEFAULT_HOME.parent
class Backend:
    def __init__(self):
        self.data = {}
    def set_password(self,s,k,v):
        assert s == SERVICE + ('.' + name if slot != '1' else '')
        self.data[(s,k)] = v
    def get_password(self,s,k):
        return self.data.get((s,k))
    def delete_password(self,s,k):
        del self.data[(s,k)]
backend = Backend()
auth._vault = AppVault(core.ROOT, backend)
if op == 'disconnect':
    backend.delete_password = lambda *args: None
    onboarding.handle({'source':kind,'operation':'disconnect'})
    assert not auth._vault._owner(kind+':default')
    sys.exit(0)
if slot != '1':
    for wrong in ('imap', 'notion' if kind != 'notion' else 'gmail'):
        try:
            onboarding.handle({'source':wrong, 'operation':'disconnect'})
        except RuntimeError as e:
            assert str(e) == 'invalid_request'
        else:
            raise AssertionError('mixed provider setup')
    try:
        auth.save(kind,'other',{})
    except ValueError:
        pass
    else:
        raise AssertionError('unexpected alias')
marker = kind + slot
auth.save(kind, 'default', {'token':marker, 'app':'cli_test'})
assert auth.load(kind, 'default')['token'] == marker
if kind in ('gmail','notion'):
    import jarvis_connectors.cli as cli
    class Fake:
        def identity(self): return marker
        def items(self, limit, previous):
            return [core.Item('same','2026-12-21T12:00:00Z','Shared',marker)]
    cli.connect = lambda provider: Fake()
    onboarding.handle({'source':kind,'operation':'sync'})
    try:
        core.Store().check_account(kind+':default','wrong')
    except RuntimeError as e:
        assert str(e) == 'account_changed'
    else:
        raise AssertionError('changed user')
else:
    from jarvis_connectors.github import GitHubConnector
    from jarvis_connectors.feishu import FeishuConnector
    subdir = ROOT / kind
    subdir.mkdir(mode=0o700, exist_ok=True)
    (subdir/'use-token').touch()
    (subdir/'settings.json').write_text(json.dumps({'uid':marker}))
    obj = GitHubConnector() if kind == 'github' else FeishuConnector()
    assert obj.home == subdir
    from jarvis_connectors.github.api import environment
    from jarvis_connectors.feishu.transport import OfficialCLI
    if kind == 'github':
        assert environment().get('GH_CONFIG_DIR') == (str(subdir / 'gh') if slot != '1' else None)
    else:
        assert OfficialCLI().cli[-1] == ('jarvis-' + name if slot != '1' else 'jarvis')
if slot != '1':
    # Simulate a lost receipt with a valid legacy cache. No default secret may be consulted.
    ref = auth._vault._file(kind+':default')
    old = ref.read_bytes()
    ref.unlink()
    assert auth._vault._owner(kind+':default') is None
    ref.write_bytes(old)
"""


@pytest.mark.parametrize("kind", KINDS)
def test_independent_accounts(kind, tmp_path):
    import sqlite3

    def run(n, op="connect"):
        subprocess.run(
            [sys.executable, "-I", "-B", "-c", SCRIPT, str(PKG), kind, str(n), op],
            env=dict(os.environ, HOME=str(tmp_path)),
            check=True,
            timeout=30,
        )

    base = tmp_path / "Library/Application Support/Jarvis"
    slots = [base, *(base / f"Accounts/account-{kind}-{i}" for i in (2, 3))]
    for n in (1, 2, 3):
        run(n)
    refs = [root / f"connectors/connections/{kind}:default.ref" for root in slots]
    initial = [ref.read_bytes() for ref in refs]
    assert len(set(initial)) == 3
    for n, root in enumerate(slots, 1):
        if kind in ("gmail", "notion"):
            db = sqlite3.connect(root / "connectors/records.sqlite3")
            row = db.execute("select payload from records where id='same'").fetchone()
            db.close()
            assert json.loads(row[0])["body"] == kind + str(n)
        else:
            assert json.loads((root / kind / "settings.json").read_bytes())[
                "uid"
            ] == kind + str(n)
    run(2, "disconnect")
    assert [ref.read_bytes() for ref in refs] == [initial[0], b"off", initial[2]]


@pytest.mark.parametrize("kind", KINDS)
def test_command_scope(kind, tmp_path, monkeypatch):
    # Exercise parsing separately from import-time isolation in the process tests.
    monkeypatch.setenv("HOME", str(tmp_path))
    monkeypatch.delitem(sys.modules, "jarvis_connectors.core", raising=False)
    monkeypatch.setattr(accounts, "active", None)
    monkeypatch.setattr(accounts, "provider", None)
    name = f"account-{kind}-2"
    for bad in ["1", "02", "1000000000", "+2", "2/..", "2\\n", "２"]:
        assert not accounts.select([f"account-{kind}-{bad}", "--setup"])
    for argv in [
        ["--cli", "sync", "imap"],
        ["--cli", "sync", kind, "--profile=other"],
        ["--sync", "sync", "imap"],
        ["--cli", kind, "deploy"],
        ["--cli", "jarvis", "status"],
        ["--cli", "sync", "notion" if kind != "notion" else "gmail"],
        ["--setup", "spare"],
        ["--account", name, "--setup"],
    ]:
        assert not accounts.select([name, *argv])
    slot = accounts.root() / "Accounts" / name
    slot.parent.mkdir(parents=True)
    slot.symlink_to(tmp_path)
    assert not accounts.select([name, "--setup"])
    slot.unlink()
    argv = (
        ["--cli", kind, "sync"]
        if kind in ("github", "feishu")
        else ["--sync", "sync", kind]
    )
    assert accounts.select([name, *argv])
    assert accounts.root() == slot
    assert not accounts.select([name, "--setup"])


def test_explicit_batch_only(tmp_path, monkeypatch):
    key = "account-github-2"
    local = tmp_path / "Accounts" / key / "github"
    local.mkdir(parents=True)
    (local / "settings.json").write_text("{}")
    assert accounts.bound(tmp_path, key)
    assert service.plan([key])["ProgramArguments"][-1] == key
    for bad in ("account-gmail-2", "account-github-02", "account-feishu-2/.."):
        with pytest.raises(RuntimeError):
            service.plan([bad])
    monkeypatch.setattr(onboarding, "ROOT", tmp_path)
    monkeypatch.setattr(onboarding, "settings", lambda _: {"include": []})
    assert key in {row["id"] for row in onboarding.inventory("jarvis")["rows"]}
    monkeypatch.setattr(reader, "ROOT", tmp_path)
    called = []

    def run(argv, **kw):
        called.append(argv)
        return subprocess.CompletedProcess(argv, 0)

    monkeypatch.setattr(subprocess, "run", run)
    assert reader.one(key)["ok"]
    assert called[0][1:] == [
        "--connector",
        "--account",
        key,
        "--cli",
        "github",
        "sync",
        "--background",
    ]
    (local / "use-token").touch()
    assert not reader.one(key)["ok"] and len(called) == 1
    monkeypatch.setattr(onboarding, "settings", lambda _: {"include": [key, "github"]})
    choices = onboarding.inventory("jarvis")
    assert choices["selected"] == ["github"]
    assert key not in {row["id"] for row in choices["rows"]}
    (tmp_path / "jarvis").mkdir()
    (tmp_path / "jarvis/timing-v1.json").write_text(json.dumps({key: {"minutes": 0}}))
    assert not timing.due(tmp_path, key, {}, 100000)
    assert timing.due(tmp_path, "github", {}, 100000)
