"""Offline tests for user-owned profiles, browser login, and the setup pipe."""

import io
import json
import os
import select
import signal
import subprocess
import sys
from types import SimpleNamespace

import pytest

from jarvis_connectors.feishu import cli_setup as setup
from jarvis_connectors.feishu import global_cli, materials
from jarvis_connectors.feishu.transport import OfficialCLI, Problem
from jarvis_connectors.jarvis import onboarding


@pytest.fixture
def home(tmp_path, monkeypatch):
    monkeypatch.setenv("HOME", str(tmp_path))
    root = tmp_path / "Library/Application Support/Jarvis"
    monkeypatch.setattr(onboarding, "ROOT", root)
    local = root / "feishu"
    local.mkdir(parents=True)
    return local


@pytest.fixture
def cli(home, monkeypatch):
    state = SimpleNamespace(
        profiles=[
            {"name": "team", "brand": "feishu", "effective": True, "appId": "app"}
        ],
        uid="alice",
        who="alice",
        grants={"drive:drive", "docx:document:readonly"},
        login="alice",
        denied=False,
        calls=[],
        events=[],
    )

    def run(binary, args, *, setup_progress=None, timeout=None):
        assert binary == "/fake"
        state.calls.append(args)
        if args == ["profile", "list"]:
            return state.profiles
        if args[:2] == ["config", "init"]:
            assert "--new" in args and "--name" in args
            name = args[args.index("--name") + 1]
            assert all(p["name"] != name for p in state.profiles)
            setup_progress(setup.page("https://open.feishu.cn/app", "setup"))
            state.profiles.append({"name": name, "brand": "feishu", "appId": "app"})
            return
        assert args[0] == "--profile"
        assert args[1] in [p["name"] for p in state.profiles]
        if args[2:] == ["auth", "status", "--json"]:
            user = {
                "openId": state.uid,
                "available": bool(state.uid),
                "scope": " ".join(state.grants),
                "userName": "Name",
                "tokenStatus": "ready",
            }
            return {"appId": "app", "brand": "feishu", "identities": {"user": user}}
        if args[2:] == ["whoami", "--as", "user"]:
            return {
                "appId": "app",
                "brand": "feishu",
                "identity": "user",
                "onBehalfOf": {"openId": state.who},
            }
        assert args[2:4] == ["auth", "login"]
        if "--no-wait" in args:
            state.requested = set(args[args.index("--scope") + 1].split())
            return {
                "device_code": "secret-code",
                "verification_url": "https://accounts.feishu.cn/verify",
            }
        assert args[4:] == ["--device-code", "secret-code", "--json"]
        state.uid = state.login
        if not state.denied:
            state.grants = state.requested

    monkeypatch.setattr(global_cli, "resolve", lambda: ("/fake", "1.0.98"))
    monkeypatch.setattr(setup, "run", run)
    return state


def request(home, cli, purpose="documents", action="status", **kwargs):
    data = dict(operation="feishu_cli_" + action, purpose=purpose, **kwargs)
    return setup.handle(data, home, cli.events.append)["feishu"]


def test_upgrade_preserves_grants_and_pins_profile(home, cli):
    token = home / "use-token"
    token.touch()
    status = request(home, cli)
    assert status["state"] == "permission" and status["missing"] == ["search:docs:read"]
    prior = cli.grants.copy()
    result = request(home, cli, action="connect", stamp=status["stamp"], profile="team")
    assert result["state"] == "connected" and not token.exists()
    assert cli.requested == prior | {"search:docs:read"}
    assert [e["phase"] for e in cli.events] == ["login"]
    assert global_cli.binding(home) == {
        "profile": "team",
        "app": "app",
        "user": "alice",
    }
    cli.profiles[0]["effective"] = False
    cli.profiles.insert(
        0, {"name": "other", "brand": "feishu", "appId": "other", "effective": True}
    )
    assert request(home, cli)["profile"] == "team"
    client = OfficialCLI(home)
    assert client.cli == ["/fake", "--profile", "team"]
    client.call = lambda *a: {
        "identity": "user",
        "brand": "feishu",
        "appId": "app",
        "onBehalfOf": {"openId": "bob"},
    }
    with pytest.raises(Problem, match="account_changed"):
        client.identity()
    request(home, cli, action="disconnect")
    assert not (home / global_cli.BINDING).exists()
    with pytest.raises(Problem, match="login_required"):
        OfficialCLI(home)
    assert not any("logout" in args for args in cli.calls)


def test_first_setup_requires_confirmation_and_avoids_profile_overwrite(home, cli):
    cli.profiles = [{"name": "jarvis", "brand": "lark", "appId": "other"}]
    cli.uid = None
    cli.grants.clear()
    assert request(home, cli)["state"] == "setup"
    info = request(home, cli, action="connect")
    assert info["state"] == "ready" and info["profile"] != "jarvis"
    assert [e["phase"] for e in cli.events] == ["setup", "login"]
    assert not (home / global_cli.BINDING).exists()
    request(home, cli, action="connect", profile=info["profile"], stamp=info["stamp"])
    assert global_cli.binding(home)["user"] == "alice"


def test_explicit_install_then_browser_or_existing_profile(home, cli, monkeypatch):
    from jarvis_connectors.feishu import installer

    installed = []
    monkeypatch.setattr(installer, "install", lambda: installed.append(True))
    request(home, cli)
    assert not installed
    status = request(home, cli, "account", "install")
    assert installed == [True] and status["state"] == "ready"
    assert not cli.events and not (home / global_cli.BINDING).exists()
    cli.profiles.clear()
    cli.uid = None
    cli.grants.clear()
    status = request(home, cli, "account", "install")
    assert [e["phase"] for e in cli.events] == ["setup", "login"]
    assert cli.requested == set(setup.DOC)
    assert status["state"] == "ready" and not (home / global_cli.BINDING).exists()


def test_native_cli_install_checks_archive_before_replacing(home, monkeypatch):
    import hashlib
    import tarfile

    from jarvis_connectors.feishu import installer

    archive = io.BytesIO()
    content = b"native fixture"
    with tarfile.open(fileobj=archive, mode="w:gz") as tar:
        item = tarfile.TarInfo("lark-cli")
        item.size = len(content)
        tar.addfile(item, io.BytesIO(content))
    blob = archive.getvalue()
    monkeypatch.setattr(installer, "architecture", lambda: "arm64")
    monkeypatch.setitem(installer.DIGESTS, "arm64", hashlib.sha256(blob).hexdigest())
    monkeypatch.setattr(installer, "download", lambda arch: blob)
    installer.install()
    target = global_cli.managed_directory() / "lark-cli"
    assert target.read_bytes() == content and target.stat().st_mode & 0o777 == 0o700
    assert target in list(global_cli.candidates())
    assert not (home / "lark-cli").exists()
    monkeypatch.setattr(installer, "download", lambda arch: blob + b"extra")
    with pytest.raises(Problem, match="cli_install_failed"):
        installer.install()
    assert target.read_bytes() == content
    target.unlink()
    target.symlink_to(home / "alternate")
    with pytest.raises(Problem, match="cli_install_failed"):
        installer.install()
    assert target.is_symlink()


@pytest.mark.parametrize(
    "change", ["denied", "wrong_login", "stale", "wrong_who", "busy", "wrong_source"]
)
def test_failed_switch_keeps_existing_credentials(home, cli, change):
    (home / "use-token").touch()
    data = {"stamp": request(home, cli)["stamp"]}
    expected = "account_changed"
    if change == "denied":
        cli.denied = True
        expected = "missing_scope"
    elif change == "wrong_login":
        cli.login = "bob"
    elif change == "stale":
        cli.uid = "bob"
    elif change == "wrong_who":
        cli.who = "bob"
    elif change == "wrong_source":
        data["account"] = materials.fingerprint("other", "bob")
    elif change == "busy":
        expected = "sync_busy"
    lock = home / ("sync.lock" if change == "busy" else "test.lock")
    with setup.exclusive(lock), pytest.raises(Problem, match=expected):
        request(home, cli, action="connect", **data)
    assert (home / "use-token").exists()
    assert not (home / global_cli.BINDING).exists()


def test_finish_setup_does_not_require_or_read_chats(home, cli):
    cli.grants.clear()
    status = request(home, cli, "account")
    assert status["state"] == "ready"
    assert status["missing"] == [] and set(status["chatMissing"]) == set(setup.SCOPES)
    bound = request(home, cli, "account", "connect", stamp=status["stamp"])
    assert bound["state"] == "connected"
    assert global_cli.binding(home)["user"] == "alice"
    assert not (home / "settings.json").exists()
    assert not (home / "messages.sqlite3").exists()
    assert not cli.events and all("api" not in args for args in cli.calls)
    assert request(home, cli, "chat")["state"] == "permission"
    assert request(home, cli, "document")["state"] == "permission"


def test_fresh_login_never_requests_chat_by_default(home, cli):
    cli.uid = None
    cli.grants.clear()
    status = request(home, cli, "account")
    assert status["state"] == "login" and status["missing"] == list(setup.DOC)
    ready = request(home, cli, "account", "connect", stamp=status["stamp"])
    assert cli.requested == set(setup.DOC)
    assert ready["state"] == "ready" and not global_cli.binding(home)
    request(home, cli, "account", "connect", stamp=ready["stamp"])
    assert request(home, cli, "account")["bound"]
    assert not (home / "settings.json").exists()


def test_finish_keeps_existing_sync_range(home, cli):
    settings = home / "settings.json"
    original = b'{"app":"app","user":"alice","include":["first"],"scope":"selected"}'
    settings.write_bytes(original)
    status = request(home, cli, "account")
    request(home, cli, "account", "connect", stamp=status["stamp"])
    assert settings.read_bytes() == original
    assert not cli.events
    request(home, cli, "chat", "connect", stamp=status["stamp"])
    assert set(setup.SCOPES) <= cli.requested
    assert settings.read_bytes() == original


def test_scopes_are_action_specific(home, cli):
    assert request(home, cli, "export")["missing"] == ["docs:document:export"]
    assert request(home, cli, "wiki")["missing"] == ["wiki:node:retrieve"]
    assert request(home, cli, "document")["state"] == "ready"
    assert request(home, cli, "meetings")["missing"] == ["vc:meeting.search:read"]
    assert "docs:document:export" not in request(home, cli, "summaryExport")["missing"]
    assert all(
        scope.startswith(("im:", "contact:"))
        for scope in request(home, cli, "chat")["missing"]
    )
    (home / "settings.json").write_text(json.dumps({"app": "app", "user": "bob"}))
    assert request(home, cli)["state"] == "changed"


def test_bridge_does_not_report_device_code(home, cli, monkeypatch, capsys):
    req = {
        "source": "feishu",
        "operation": "feishu_cli_connect",
        "purpose": "documents",
        "stamp": materials.fingerprint("app", "alice"),
        "profile": "team",
    }
    monkeypatch.setattr(
        sys, "stdin", io.TextIOWrapper(io.BytesIO(json.dumps(req).encode()))
    )
    monkeypatch.setattr(signal, "signal", lambda *_: None)
    assert onboarding.main() == 0
    output = capsys.readouterr()
    assert "secret-code" not in output.out and not output.err
    event, result = map(json.loads, output.out.splitlines())
    assert event["phase"] == "login" and result["feishu"]["state"] == "connected"


@pytest.mark.parametrize(
    "url",
    [
        "http://accounts.feishu.cn",
        "https://accounts.feishu.cn.evil.com",
        "https://evil.com@accounts.feishu.cn",
        "https://open.feishu.cn",
        "https://[bad",
        "file:///tmp/a",
    ],
)
def test_reject_untrusted_login(url):
    with pytest.raises(Problem, match="feishu_browser"):
        setup.page(url, "login")


def test_native_nvm_resolution_without_node(home, tmp_path, monkeypatch):
    monkeypatch.setenv("PATH", "/usr/bin:/bin")
    monkeypatch.delenv("JARVIS_FEISHU_PATH", raising=False)
    node = tmp_path / ".nvm/versions/node/v22.1.0"
    package = node / "lib/node_modules/@larksuite/cli"
    for path in [node / "bin", package / "scripts", package / "bin"]:
        path.mkdir(parents=True)
    wrapper = package / "scripts/run.js"
    wrapper.touch()
    (node / "bin/lark-cli").symlink_to(wrapper)
    native = package / "bin/lark-cli"
    native.write_text(
        "#!/bin/sh\necho '1.2.3 --no-wait --device-code --scope --new --name --lang'\n"
    )
    native.chmod(0o700)
    assert global_cli.resolve() == (str(native.resolve()), "1.2.3")
    native.write_text("#!/bin/sh\necho '1.0.0'\n")
    monkeypatch.setattr(global_cli, "candidates", lambda: [native])
    with pytest.raises(Problem, match="cli_incompatible"):
        global_cli.resolve()
    monkeypatch.setattr(global_cli, "candidates", list)
    with pytest.raises(Problem, match="install_cli_first"):
        global_cli.resolve()


def test_stream_separates_progress_and_hides_errors(home):
    events = []
    fake = home / "fake"
    fake.write_text(
        "#!/bin/sh\necho 'https://evil.com' >&2\necho 'https://open.feishu.cn/app' >&2\n"
    )
    fake.chmod(0o700)
    setup.run(str(fake), ["config", "init"], setup_progress=events.append)
    assert events == [{"phase": "setup", "page": "https://open.feishu.cn/app"}]
    assert setup.run("/bin/sh", ["-c", "echo progress >&2; echo '{}'"]) == {}
    with pytest.raises(Problem, match="^missing_scope$"):
        setup.run(
            "/bin/sh",
            [
                "-c",
                """echo '{"error":{"code":99991679,"message":"sensitive"}}' >&2; exit 1""",
            ],
        )
    with pytest.raises(Problem, match="timeout"):
        setup.run("/bin/sleep", ["2"], timeout=0.04)


def test_cancel_setup_stops_external_process_and_releases_lock(home, tmp_path):
    executable = tmp_path / "lark-cli"
    executable.write_text("""#!/bin/sh
case "$*" in
    --version) echo 1.0.98 ;;
    *--help) echo '--no-wait --device-code --scope --new --name --lang' ;;
    'profile list') echo '[]' ;;
    'config init '*)
        echo $$ > "$HOME/pid"
        echo 'https://open.feishu.cn/app' >&2
        exec /bin/sleep 30 ;;
    *) exit 1 ;;
esac
""")
    executable.chmod(0o700)
    (home / "use-token").touch()
    payload = {
        "source": "feishu",
        "operation": "feishu_cli_connect",
        "purpose": "document",
    }
    with subprocess.Popen(
        [
            sys.executable,
            "-c",
            "from jarvis_connectors.jarvis.onboarding import main; main()",
        ],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        env=dict(os.environ, JARVIS_FEISHU_PATH=str(tmp_path)),
        text=True,
    ) as child:
        try:
            child.stdin.write(json.dumps(payload))
            child.stdin.close()
            assert select.select([child.stdout], [], [], 8)[0]
            assert json.loads(child.stdout.readline())["phase"] == "setup"
            pid = int((tmp_path / "pid").read_text())
            child.terminate()
            assert child.wait(timeout=4) == 130
            with pytest.raises(ProcessLookupError):
                os.kill(pid, 0)
        finally:
            if child.poll() is None:
                child.kill()
    with setup.exclusive(home.parent / "feishu-device.lock"):
        assert (home / "use-token").exists()
        assert not (home / global_cli.BINDING).exists()
