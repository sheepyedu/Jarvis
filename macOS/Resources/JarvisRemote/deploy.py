"""Mac deploy client and self-contained SSH bootstrap. The JSON response is private."""

import argparse
import base64
import fcntl
import hashlib
import http.client
import json
import os
import re
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import uuid
from contextlib import closing
from pathlib import Path

VERSION = "1.02"
DAEMON = "jarvis_remote_daemon.py"
FILES = (DAEMON, "peer_mcp.py", "deploy.py", "codex_reader.py")


def bundle():
    here = Path(__file__).resolve().parent
    files = {name: (here / name).read_bytes() for name in FILES[:-1]}
    rel = "jarvis_connectors/codex_remote/reader.py"
    paths = [
        here / "codex_reader.py",
        here.parent.parent.parent / "connectors" / rel,
        here.parent / "Connector" / rel,
    ]
    for p in paths:
        if p.is_file():
            files["codex_reader.py"] = p.read_bytes()
            break
    else:
        reader = next((here.parent / "Connector").rglob(rel), None)
        if reader is None:
            raise RuntimeError("codex_remote_reader_missing")
        files["codex_reader.py"] = reader.read_bytes()
    return files


def hashes(files):
    return {k: hashlib.sha256(v).hexdigest() for k, v in files.items()}


def digest(manifest):
    return hashlib.sha256(json.dumps(manifest, sort_keys=True).encode()).hexdigest()


def verify_identity(port, pin, timeout=3):
    with closing(
        http.client.HTTPConnection("127.0.0.1", int(port), timeout=timeout)
    ) as conn:
        conn.request(
            "GET",
            "/v1/identity",
            headers={"Authorization": "Bearer " + pin["auth_token"]},
        )
        resp = conn.getresponse()
        if resp.status != 200:
            raise RuntimeError("identity_refused")
        actual = json.loads(resp.read(65536))
    for k in ("server_instance_id", "host_id", "version", "pid"):
        if not pin.get(k) or pin[k] != actual.get(k):
            raise RuntimeError("identity_mismatch_" + k)
    return actual


def incumbent_live_sessions(pin):
    def fetch(path):
        with closing(
            http.client.HTTPConnection("127.0.0.1", int(pin["port"]), timeout=5)
        ) as conn:
            conn.request(
                "GET", path, headers={"Authorization": "Bearer " + pin["auth_token"]}
            )
            response = conn.getresponse()
            if response.status == 404 and path == "/v1/status":
                return None
            if response.status != 200:
                raise RuntimeError("incumbent_status_refused")
            result = json.loads(response.read())
            if not isinstance(result, dict):
                raise TypeError("invalid_incumbent_status")
            return result

    # Only a missing endpoint indicates the old protocol. Never treat a failed
    # probe or a malformed response as evidence that the daemon is idle.
    result = fetch("/v1/status")
    if result is not None:
        count = result.get("live_sessions")
        if (
            result.get("verdict") != "ok"
            or type(count) is not int
            or count < 0
            or any(
                result.get(k) != pin[k]
                for k in ("server_instance_id", "host_id", "version", "pid")
            )
        ):
            raise RuntimeError("invalid_incumbent_status")
        return count
    count = 0
    for kind in ("agent", "pty"):
        sessions = fetch(f"/v1/{kind}/list")["sessions"]
        if not isinstance(sessions, list):
            raise TypeError("invalid_incumbent_list")
        count += sum(row["verdict"] == "live" for row in sessions)
    return count


def switch(root, target):
    current = root / "current"
    if target is None:
        current.unlink(missing_ok=True)
        return
    link = root / (".switch-" + uuid.uuid4().hex)
    link.symlink_to(target)
    os.replace(link, current)


def verify_files(path, manifest):
    if path.is_symlink() or {p.name for p in path.iterdir()} != set(FILES):
        raise RuntimeError("unexpected_bundle_contents")
    for name, h in manifest.items():
        p = path / name
        if (
            p.is_symlink()
            or not p.is_file()
            or hashlib.sha256(p.read_bytes()).hexdigest() != h
        ):
            raise RuntimeError("hash_mismatch_" + name)


def stage(releases, target, manifest, receive):
    if not target.exists():
        staging = Path(tempfile.mkdtemp(prefix=".stage-", dir=releases))
        try:
            files = receive()
            if set(files) != set(FILES):
                raise RuntimeError("incomplete_upload")
            for name in FILES:
                path = staging / name
                path.write_bytes(files[name])
                path.chmod(0o400)
            verify_files(staging, manifest)
            staging.rename(target)
        finally:
            if staging.exists():
                shutil.rmtree(staging)
    verify_files(target, manifest)
    result = subprocess.run(
        [sys.executable, "-I", "-B", str(target / DAEMON), "--preflight"],
        check=False,
        capture_output=True,
        timeout=20,
        stdin=subprocess.DEVNULL,
    )
    if result.returncode:
        raise RuntimeError(
            "preflight failed: " + result.stderr.decode(errors="replace")[-1500:]
        )
    target.chmod(0o500)


def private_dir(path):
    path.mkdir(parents=True, mode=0o700, exist_ok=True)
    if path.is_symlink() or path.stat().st_uid != os.getuid():
        raise PermissionError("unsafe_directory")
    path.chmod(0o700)


def activate(
    root, version, manifest, receive, pinned_host_id=None, defer_if_busy=False
):
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,63}", version) or set(
        manifest
    ) != set(FILES):
        raise ValueError("invalid_release")
    root = Path(root).absolute()
    state = root / "state"
    releases = root / "releases"
    for p in (root, state, releases):
        private_dir(p)
    target = releases / (version + "-" + digest(manifest))
    fd = os.open(
        state / "activation.lock", os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW, 0o600
    )
    with os.fdopen(fd, "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        hostfile = state / "host_id"
        if not hostfile.exists():
            if pinned_host_id:
                raise RuntimeError("host_reinstalled")
            with os.fdopen(
                os.open(hostfile, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w"
            ) as out:
                out.write(uuid.uuid4().hex)
        host_id = hostfile.read_text().strip()
        if pinned_host_id and pinned_host_id != host_id:
            raise RuntimeError("host_identity_changed")
        active = state / "daemon.json"
        previous = json.loads(active.read_text()) if active.exists() else None
        current = root / "current"
        prior = os.readlink(current) if current.is_symlink() else None
        # The committed descriptor is authoritative after interruption between renames.
        if previous:
            if previous["host_id"] != host_id:
                raise RuntimeError("incumbent_identity_changed")
            committed = previous.get("release")
            if committed and committed != prior:
                if Path(committed).parent != releases or not Path(committed).is_dir():
                    raise RuntimeError("invalid_activation_record")
                switch(root, committed)
                prior = committed
        running = False
        if previous:
            try:
                verify_identity(previous["port"], previous)
                running = True
            except ConnectionRefusedError:
                pass
            except Exception as exc:
                raise RuntimeError("incumbent_unverifiable: " + str(exc)) from exc
        if prior == str(target) and running:
            verify_files(target, manifest)
            return dict(status="already_active", **previous)
        stage(releases, target, manifest, receive)
        if running and defer_if_busy:
            count = incumbent_live_sessions(previous)
            if count:
                return dict(
                    status="deferred",
                    reason="live_sessions",
                    live_sessions=count,
                    staged_release=str(target),
                    **previous,
                )
        ready = state / (".candidate-" + uuid.uuid4().hex)
        proc = None
        switch(root, target)
        try:
            with tempfile.TemporaryFile(dir=state) as errors:
                proc = subprocess.Popen(
                    [
                        sys.executable,
                        "-I",
                        "-B",
                        str(target / DAEMON),
                        "--state",
                        str(state),
                        "--ready",
                        str(ready),
                        "--version",
                        version,
                        "--host-id",
                        host_id,
                    ],
                    stdin=subprocess.DEVNULL,
                    stdout=subprocess.DEVNULL,
                    stderr=errors,
                    start_new_session=True,
                    cwd=root,
                )
                deadline = time.monotonic() + 12
                while not ready.exists():
                    if proc.poll() is not None:
                        errors.seek(0)
                        raise RuntimeError(
                            f"candidate exited {proc.returncode}: "
                            + errors.read()[-1500:].decode(errors="replace")
                        )
                    if time.monotonic() >= deadline:
                        raise RuntimeError("candidate readiness timeout")
                    time.sleep(0.03)
                pin = json.loads(ready.read_text())
                if (
                    pin["pid"] != proc.pid
                    or pin["version"] != version
                    or pin["host_id"] != host_id
                ):
                    raise RuntimeError("candidate_descriptor_mismatch")
                verify_identity(pin["port"], pin)
                pin["release"] = str(target)
                ready.write_text(json.dumps(pin))
                ready.chmod(0o600)
                os.replace(ready, active)
        except BaseException:
            switch(root, prior)
            if proc and proc.poll() is None:
                proc.kill()
                proc.wait()
            ready.unlink(missing_ok=True)
            raise
        if running:
            try:
                verify_identity(previous["port"], previous)
                os.kill(previous["pid"], signal.SIGTERM)
            except (RuntimeError, OSError, http.client.HTTPException):
                pass
        return dict(status="activated", **pin)


def ssh_command(host, port=None, user=None, identity_file=None, proxy_jump=None):
    if not re.fullmatch(r"[A-Za-z0-9_:][A-Za-z0-9_.:-]*", host):
        raise ValueError("invalid_host")
    control = Path.home() / ".jarvis-remote" / "ssh"
    private_dir(control)
    cmd = [
        "/usr/bin/ssh",
        "-T",
        "-o",
        "BatchMode=yes",
        "-o",
        "StrictHostKeyChecking=yes",
        "-o",
        "ControlMaster=auto",
        "-o",
        "ControlPersist=60",
        "-o",
        "ControlPath=" + str(control / "%C"),
        "-o",
        "ConnectTimeout=30",
        "-o",
        "ServerAliveInterval=15",
        "-o",
        "ServerAliveCountMax=3",
        "-o",
        "ForwardAgent=no",
        "-o",
        "ForwardX11=no",
        "-o",
        "ClearAllForwardings=yes",
    ]
    if port is not None:
        if not 1 <= int(port) <= 65535:
            raise ValueError("invalid_port")
        cmd += ["-p", str(port)]
    if user:
        if not re.fullmatch(r"[a-zA-Z0-9_][a-zA-Z0-9_.-]*", user):
            raise ValueError("invalid_user")
        cmd += ["-l", user]
    if identity_file:
        cmd += ["-i", os.path.expanduser(identity_file)]
    if proxy_jump:
        if (
            not re.fullmatch(r"[A-Za-z0-9_\[][A-Za-z0-9_:.,@\[\]-]*", proxy_jump)
            or ",-" in proxy_jump
        ):
            raise ValueError("invalid_proxy_jump")
        cmd += ["-J", proxy_jump]
    return cmd + [
        host,
        "python3 -I -B -c 'import sys;exec(sys.stdin.buffer.read(int(sys.stdin.buffer.readline())))'",
    ]


def bootstrap():
    def receive():
        print("upload", flush=True)
        return {
            k: base64.b64decode(v, validate=True)
            for k, v in json.loads(sys.stdin.buffer.readline()).items()
        }

    try:
        header = json.loads(sys.stdin.buffer.readline())
        result = activate(Path.home() / ".jarvis-remote", receive=receive, **header)
    except Exception as exc:  # noqa: BLE001 - serialize bootstrap failures
        result = {"error": str(exc)}
    print(json.dumps(result), flush=True)


def deploy(
    host=None,
    *,
    local_test_root=None,
    version=VERSION,
    pinned_host_id=None,
    defer_if_busy=False,
    **ssh,
):
    files = bundle()
    header = {
        "version": version,
        "manifest": hashes(files),
        "pinned_host_id": pinned_host_id,
        "defer_if_busy": defer_if_busy,
    }
    if local_test_root is not None:
        if host:
            raise ValueError("choose_one_target")
        return activate(local_test_root, receive=lambda: files, **header)
    if not host:
        raise ValueError("host_required")
    src = (
        b"__name__='jarvis_bootstrap'\n"
        + Path(__file__).read_bytes()
        + b"\nbootstrap()\n"
    )
    with subprocess.Popen(
        ssh_command(host, **ssh),
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        bufsize=0,
    ) as proc:
        try:

            def send(data):
                view = memoryview(data)
                while view:
                    view = view[proc.stdin.write(view) :]

            send(
                str(len(src)).encode()
                + b"\n"
                + src
                + json.dumps(header).encode()
                + b"\n"
            )
            for _ in range(2):
                if not select.select([proc.stdout], [], [], 180)[0]:
                    raise RuntimeError("deploy_timeout")
                line = proc.stdout.readline()
                if line == b"upload\n":
                    send(
                        json.dumps(
                            {k: base64.b64encode(v).decode() for k, v in files.items()}
                        ).encode()
                        + b"\n"
                    )
                    continue
                if not line:
                    raise RuntimeError("ssh_disconnected")
                result = json.loads(line)
                if "error" in result:
                    raise RuntimeError(result["error"])
                return result
            raise RuntimeError("unexpected_deploy_reply")
        except BaseException:
            proc.kill()
            raise


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--host")
    parser.add_argument("--port", type=int)
    parser.add_argument("--user")
    parser.add_argument("--identity-file")
    parser.add_argument("--proxy-jump")
    parser.add_argument("--pinned-host-id")
    parser.add_argument("--defer-if-busy", action="store_true")
    parser.add_argument("--local-test-root")
    parser.add_argument("--version", default=VERSION)
    try:
        print(json.dumps(deploy(**vars(parser.parse_args()))))
    except Exception as exc:  # noqa: BLE001 - structured CLI errors
        print(json.dumps({"error": str(exc)}), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
