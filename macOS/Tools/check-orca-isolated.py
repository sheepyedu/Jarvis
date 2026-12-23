"""Exercise a real Orca server with an empty, disposable local account.

Never attach to an already running user's environment. No desktop control,
network pairing, model traffic, external repositories or real user files.
"""

import contextlib
import json
import os
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
import uuid
from pathlib import Path

ORCA = shutil.which("orca")
APP = Path(sys.argv[1]).resolve()
assert ORCA and APP.is_file()
os.umask(0o077)


def daemons(root):
    values = subprocess.check_output(["/bin/ps", "-axo", "pid=,command="], text=True)
    base = str(root / "data") + "/"
    for line in values.splitlines():
        parts = line.strip().split(maxsplit=1)
        if (
            len(parts) == 2
            and parts[1].startswith(base + "orcad-artifacts/")
            and "/daemon-entry.js --socket " + base + "daemon/" in parts[1]
        ):
            yield int(parts[0])


def stop_daemons(root):
    for child in daemons(root):
        with contextlib.suppress(ProcessLookupError):
            os.kill(child, signal.SIGTERM)
    for _ in range(50):
        if not list(daemons(root)):
            return
        time.sleep(0.1)
    raise RuntimeError("Isolated daemon failed to exit")


@contextlib.contextmanager
def server(prepare=None):
    with tempfile.TemporaryDirectory(prefix="jid-", dir="/tmp") as folder:
        root = Path(folder).resolve()
        user = root / "data"
        fake = root / "profile"
        project = root / "demo"
        for d in (user, fake, project, root / "tmp"):
            d.mkdir(mode=0o700)
        env = {
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "LC_ALL": "en_US.UTF-8",
            "HOME": str(fake),
            "CFFIXED_USER_HOME": str(fake),
            "TMPDIR": str(root / "tmp") + "/",
            "ORCA_USER_DATA_PATH": str(user),
            "ORCA_INSTANCE_ID": str(uuid.uuid4()),
            "ORCA_SERVE_RUNTIME": "orcad",
        }

        if prepare is not None:
            prepare(env, project, fake)

        def invoke(*cmd):
            out = subprocess.run(
                cmd,
                cwd=project,
                env=env,
                stdin=subprocess.DEVNULL,
                capture_output=True,
                timeout=20,
                check=False,
            )
            try:
                return json.loads(out.stdout)
            except (ValueError, UnicodeError):
                raise RuntimeError(
                    f"Invalid reply: {out.returncode} {str(cmd[0])[-10:]}"
                )

        bridge = [APP, "--jarvis-id"]
        assert not invoke(*bridge, "capabilities")["orca_enabled"]
        rule = fake / "Library/Application Support/Jarvis/jarvis/timing-v1.json"
        rule.parent.mkdir(parents=True)
        rule.write_text(json.dumps({"orca": {"enabled": True, "orcaLink": True}}))
        assert invoke(*bridge, "capabilities")["orca_enabled"], (
            "separate test profile not active"
        )
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            port = s.getsockname()[1]
        with tempfile.TemporaryFile() as log:
            proc = subprocess.Popen(
                [
                    ORCA,
                    "serve",
                    "--bind",
                    "127.0.0.1",
                    "--port",
                    str(port),
                    "--no-pairing",
                    "--refuse-public",
                    "--project-root",
                    str(project),
                    "--json",
                ],
                cwd=project,
                env=env,
                stdin=subprocess.DEVNULL,
                stdout=log,
                stderr=log,
                start_new_session=True,
            )
            try:
                # Fresh profiles initialize the daemon before listening. Bound
                # cold startup independently of command and receipt deadlines.
                started = time.monotonic()
                while time.monotonic() - started < 180:
                    if proc.poll() is not None:
                        log.seek(0)
                        print(
                            "test-only serve exited",
                            proc.returncode,
                            log.read(500).decode(errors="replace"),
                        )
                        raise RuntimeError("server did not start")
                    try:
                        with socket.create_connection(("127.0.0.1", port), timeout=0.1):
                            break
                    except OSError:
                        time.sleep(0.2)
                else:
                    raise RuntimeError("isolated server did not bind loopback in 180s")
                print(f"isolated Orca loopback ready in {time.monotonic() - started:.1f}s", flush=True)
                assert any(user.iterdir()), "missing temporary profile"
                for _ in range(10):
                    tree = invoke(
                        ORCA, "worktree", "list", "--environment", "local", "--json"
                    )
                    if tree.get("ok"):
                        break
                    time.sleep(0.35)
                status = invoke(ORCA, "status", "--environment", "local", "--json")
                metadata = status.get("result", {})
                reported = metadata.get("app", {}).get("pid")
                assert reported and os.getpgid(reported) == proc.pid, (
                    "not a child",
                    reported,
                    proc.pid,
                )
                if str(project) not in json.dumps(tree):
                    added = invoke(
                        ORCA,
                        "repo",
                        "add",
                        "--path",
                        str(project),
                        "--kind",
                        "folder",
                        "--environment",
                        "local",
                        "--json",
                    )
                    assert added.get("ok"), added.get("error")
                    tree = invoke(
                        ORCA, "worktree", "list", "--environment", "local", "--json"
                    )
                assert str(project) in json.dumps(tree), (
                    list(tree),
                    list(added.get("result", {})),
                )
                print(
                    "PASS verified only the temporary ORCA profile is being addressed"
                )
                yield invoke, rule, project
            finally:
                if proc.poll() is None:
                    os.killpg(proc.pid, signal.SIGINT)
                    try:
                        proc.wait(8)
                    except subprocess.TimeoutExpired:
                        os.killpg(proc.pid, signal.SIGTERM)
                        proc.wait(6)
                stop_daemons(root)


def exercise():
    with server() as (invoke, rule, project):

        def direct(*args):
            return invoke(ORCA, *args, "--environment", "local", "--json")

        def jarvis(*args):
            return invoke(APP, "--jarvis-id", "orca", *args, "--environment", "local")

        for cmd in (
            ("agent", "list"),
            ("agent", "installed"),
            ("agent", "hooks", "status"),
            ("orchestration", "run-list"),
        ):
            left = direct(*cmd)
            right = jarvis(*cmd)
            print(
                cmd,
                left.get("ok"),
                right.get("ok"),
                list(left.get("result", {})),
                left.get("error", {}).get("code"),
            )
            assert (
                left.get("ok") and right.get("ok") and left["result"] == right["result"]
            )
        hooks = direct("agent", "hooks", "status")["result"]
        settings = Path(hooks["settingsPath"]).resolve()
        assert project.parent in settings.parents, "refusing non-temporary settings"
        for state in ("off", "on", "off"):
            output = invoke(APP, "--jarvis-id", "orca", "agent", "hooks", state)
            assert output.get("ok"), output.get("error", {}).get("code")
            check = direct("agent", "hooks", "status")["result"]
            assert (
                check["enabled"] == (state == "on")
                and Path(check["settingsPath"]).resolve() == settings
            )
        print("PASS isolated hook toggle, independently verified for each state")
        tree = direct("worktree", "list")["result"]["worktrees"]
        match = next(item for item in tree if str(project) in json.dumps(item))
        assert Path(match["path"]).resolve() == project
        selector = "id:" + match["id"]
        term = direct(
            "terminal",
            "create",
            "--worktree",
            selector,
            "--command",
            "/bin/sleep 240",
            "--title",
            "Synthetic coordinator",
        )
        print(
            "terminal shape",
            list(term.get("result", {})),
            term.get("error"),
            flush=True,
        )
        handle = term.get("result", {}).get("handle")
        if not handle:
            handle = term.get("result", {}).get("terminal", {}).get("handle")
        assert isinstance(handle, str) and handle.startswith("term_")

        def coord(op, *args):
            result = jarvis("orchestration", op, *args, "--from", handle)
            print(
                op,
                result.get("ok"),
                list(result.get("result", {})),
                result.get("error"),
                flush=True,
            )
            assert result.get("ok")
            return result["result"]

        run = coord("run-create", "--objective", "Jarvis synthetic verification")
        rid = run["runId"]
        assert coord("run-current")["runId"] == rid
        assert coord("run-use", "--id", rid)["runId"] == rid
        assert direct("orchestration", "run-show", "--id", rid)["ok"]
        assert jarvis("orchestration", "run-show", "--id", rid)["ok"]
        created = coord("task-create", "--spec", "synthetic integration test")
        print("TASK:", created, flush=True)
        task = created.get("task", created).get("id") or created.get("taskId")
        assert task
        dep = coord(
            "task-create", "--spec", "Only after first", "--deps", json.dumps([task])
        )
        assert dep["status"] == "pending"
        assert len(coord("task-list")["tasks"]) == 2
        gate = coord(
            "gate-create", "--task", task, "--question", "Release isolated sample?"
        )
        print("GATE:", gate, flush=True)
        gid = gate.get("gate", gate).get("id") or gate.get("gateId")
        assert gid
        coord("gate-list", "--task", task)
        coord("gate-resolve", "--id", gid, "--resolution", "approved")
        coord(
            "task-update",
            "--id",
            task,
            "--status",
            "completed",
            "--result",
            "synthetic",
        )
        ready = coord("task-list", "--ready")
        assert dep["taskId"] in json.dumps(ready) and task not in [
            x.get("taskId") for x in ready["tasks"]
        ]
        assert jarvis("orchestration", "worker-list", "--run", rid)["ok"]
        print("PASS real dependencies, approval and worker list", flush=True)
        other = direct(
            "terminal",
            "create",
            "--worktree",
            selector,
            "--command",
            "/bin/sleep 180",
            "--title",
            "Synthetic mailbox",
        )["result"]["terminal"]["handle"]
        assert other != handle
        sent = coord(
            "send",
            "--to",
            other,
            "--type",
            "question",
            "--subject",
            "Jarvis protocol",
            "--body",
            "fixture-only-Q",
        )
        assert sent["messageId"]
        inbox = jarvis("orchestration", "inbox", "--terminal", other, "--full")
        assert inbox["ok"] and "fixture-only-Q" in json.dumps(inbox)
        seen = jarvis("orchestration", "check", "--terminal", other, "--peek")
        assert seen["ok"] and "fixture-only-Q" in json.dumps(seen)
        msg = sent.get("messageId") or sent.get("id")
        assert msg
        reply = jarvis(
            "orchestration",
            "reply",
            "--from",
            other,
            "--id",
            msg,
            "--body",
            "fixture-only-A",
        )
        print("reply", reply.get("ok"), reply.get("error"), flush=True)
        assert reply["ok"]
        mail = direct("orchestration", "inbox", "--terminal", "run:" + rid, "--full")
        assert mail["ok"]
        receipts = mail["result"]["messages"]
        assert len(receipts) == 1 and receipts[0]["thread_id"] == msg
        assert (
            receipts[0]["from_handle"] == other
            and receipts[0]["to_handle"] == "run:" + rid
        )
        assert (
            receipts[0]["id"] == reply["result"]["messageId"]
            and receipts[0]["body"] == "fixture-only-A"
        )
        assert not direct("orchestration", "inbox", "--terminal", handle, "--full")[
            "result"
        ]["messages"]
        assert jarvis("orchestration", "check", "--terminal", "run:" + rid, "--peek")[
            "ok"
        ]
        print("PASS coordinator address, in-reply-to ID and exact result")
        print("PASS real isolated coordinator and second mailbox", flush=True)
        # A plain terminal is a mailbox, never a supervised model worker.
        rejected = jarvis(
            "orchestration",
            "worker-start",
            "--from",
            handle,
            "--task",
            dep["taskId"],
            "--terminal",
            other,
            "--keep-open",
            "--timeout-ms",
            "20000",
        )
        assert not rejected["ok"] and rejected["error"]["code"] == "agent_unconfigured"
        request = rejected["error"]["data"]["orchestrationRequestId"]
        receipt = jarvis("orchestration", "request-show", "--request", request)
        print("synthetic rejected mutation receipt", str(receipt)[:540], flush=True)
        assert receipt["ok"] and request in json.dumps(receipt)
        assert not jarvis("orchestration", "worker-list", "--run", rid)["result"][
            "workers"
        ]
        print(
            "PASS non-agent rejected, request ID checked without repeated submission",
            flush=True,
        )
        rule.unlink()
        assert jarvis("agent", "list").get("error") == "orca_disconnected"
        print("PASS disconnect with native server still alive")


if __name__ == "__main__":
    exercise()
