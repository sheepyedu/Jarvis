"""Real JarvisRemote subprocesses behind independently switchable loopback listeners."""

import asyncio
import atexit
import base64
import contextlib
import http.client
import json
import math
import os
import pwd
import subprocess
import sys
import threading
import time
import uuid
import zlib
from pathlib import Path

from . import LOOPBACK, ROOT, local_path, local_request, loopback_port, private_write
from .connectors import inject_local_source
from .voice_bus import pcm, wav_bytes

DAEMON = ROOT / "macOS/Resources/JarvisRemote/jarvis_remote_daemon.py"
NODES = ("gpu-1", "dev-1")
_DEFAULT_DURATION = object()
PNG = base64.b64decode(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
)
# Two synthetic 64x64 teal frames, MPEG-4 in a fragmented MP4. No ffmpeg at runtime.
MP4 = zlib.decompress(
    base64.b64decode(
        "eNqVU0Fr1EAUfrPpqlCFVaMsVDCFPQjVxa214EUie1moCItYEISa7iRuaGYTMrOhetA9qujBn+BRUBDFiCctlh78B5JD7U2PnhXqm0mXzmbbgpO8vPe+vHnzvXkzAGB54n7k85ABlEBqlHmUWRbNNQCMGRaGCQAELOlSGBnGT6WIencHGY0q+jYcOEr41kXsrKB9R6yoNY0Dsv/fuvbQIN8Y9R00LEaLdeUMb60rdaFLg3j4J/Gpq0cuoh+2nB4NXBlD+szveWiYCVNJdQo1mv87Q2PX0yge7ceBtbONl7lYDtD+xQWnWsx3bEay7wbY+LRQt4YRJ647SWf+Ur1Rb1yctVjk3psbnVHd3sbvksspV40cDAY3MPEEats6rqBjtpQyInXM+Fay+/DkZL48sWD9+WM4VZo4YjbRfaevdwinEOwiVCKHRzuEpZjLIhagJZcxXAiuEUOfdzTfRP9BoVyM6YSaf44l7qrspIiVBm1NfTh9KmTHbzNXaTmm9e7iiYidKAr0Sef9gEvStVciDFX3HDVZJceyvWHZ6K7iVZGdrTCvq3fvLh5niddEjl/ZJWcsIG9ptEmOmMKjosAcC+v38FqU8+sBg1KOt1FuorxmSApTvofKYVTp6cnqm/Tq5It0cyN7NMX+ALxsP806Pz5Nsb/s4+908zPA2hiyNYaQdKk8/WwxO1v+spE9rGbh1zzZtXFsbQ9saw8MmsyL5f7NCNRk9EQXyjYWiNoU3M542O/mP6/T0Mg="
    )
)


class ChaosProxy:
    """All socket mutations, including cancellation of old drop timers, run on one loop."""

    def __init__(self, name, target, emit):
        self.name, self.target, self.emit = name, target, emit
        self.port = 0
        self.server = self.timer = None
        self.action = "online"
        self.latency = 0
        self.clients = set()
        self.mutation = asyncio.Lock()

    async def listen(self):
        self.server = await asyncio.start_server(self.forward, LOOPBACK, self.port, reuse_address=True)
        self.port = self.server.sockets[0].getsockname()[1]

    async def forward(self, reader, writer):
        task = asyncio.current_task()
        self.clients.add(task)
        writers = [writer]
        pumps = []

        async def copy(src, dst):
            while chunk := await src.read(65536):
                if self.latency:
                    await asyncio.sleep(self.latency / 1000)
                dst.write(chunk)
                await dst.drain()
            if dst.can_write_eof():
                dst.write_eof()

        try:
            if not self.server:
                return
            upstream, to_node = await asyncio.open_connection(LOOPBACK, self.target)
            writers.append(to_node)
            pumps = [asyncio.create_task(copy(reader, to_node)), asyncio.create_task(copy(upstream, writer))]
            # Remote closes after its HTTP response, including long-lived SSE.
            await asyncio.wait(pumps, return_when=asyncio.FIRST_COMPLETED)
            if pumps[0].done() and not pumps[0].cancelled() and not pumps[0].exception():
                await pumps[1]
        except OSError:
            pass
        finally:
            for pump in pumps:
                pump.cancel()
            for stream in writers:
                stream.close()
            await asyncio.gather(*pumps, return_exceptions=True)
            self.clients.discard(task)

    async def disconnect(self):
        server, self.server = self.server, None
        if server:
            server.close()
        tasks = tuple(self.clients)
        for client in tasks:
            client.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
        if server:
            await server.wait_closed()

    async def recover(self, duration):
        await asyncio.sleep(duration)
        await self.change("online")

    async def change(self, action, latency=0, duration=0):
        async with self.mutation:
            if self.timer and self.timer is not asyncio.current_task():
                self.timer.cancel()
            self.timer = None
            if action in ("drop", "offline"):
                await self.disconnect()
            elif not self.server:
                await self.listen()
            self.action = action
            self.latency = latency if action == "latency" else 0
            # An explicit outage or latency interval is self-healing even
            # without dashboard/status polling. The next change supersedes it.
            if action == "drop" or (action in ("offline", "latency") and duration > 0):
                self.timer = asyncio.create_task(self.recover(duration))
            self.emit(
                "remote.chaos",
                node=self.name,
                action=action,
                latencyMs=self.latency,
                durationSec=duration if self.timer else 0,
            )
            return self.status()

    def status(self):
        return {
            "node": self.name,
            "action": self.action,
            "latencyMs": self.latency,
            "connections": len(self.clients),
        }

    async def close(self):
        async with self.mutation:
            if self.timer:
                self.timer.cancel()
            await self.disconnect()


def node_command(home, temp, shims, state, name):
    command = [
        str(Path(sys.executable).resolve()),
        "-IB",
        str(DAEMON.resolve()),
        "--state",
        str(state),
        "--host-id",
        name,
    ]
    if sys.platform != "darwin":
        return command
    profile = Path(__file__).with_name("remote-node.sb").read_text()
    audit = shims / "agent-control.json"
    if audit.is_file():
        port = loopback_port(json.loads(audit.read_bytes())["url"])
        profile += f'\n(allow network-outbound (remote ip "localhost:{port}"))'
    roots = {
        "PY_BASE": Path(sys.base_prefix),
        "PY_RUNTIME": Path(sys.prefix),
        "WORLD": home.parents[2],
        "LOGIN_HOME": Path(pwd.getpwuid(os.getuid()).pw_dir),
        "DAEMON": DAEMON.parent,
        "READER": ROOT / "connectors/jarvis_connectors/codex_remote",
        "SIMS": Path(__file__).parent,
        "SIMS_PARENT": Path(__file__).parent.parent,
        "SHIMS": shims,
        "NODE_HOME": home,
        "NODE_TMP": temp,
    }
    # Resolve every parent via stat while denying file contents and enumeration.
    parents = sorted({str(p) for root in roots.values() for p in Path(root).resolve().parents})
    args = ["/usr/bin/sandbox-exec"]
    # Homebrew puts the stdlib's SQLite / TLS / compression dependencies
    # outside Python's prefix. Only grant the concrete library files.
    if Path(sys.base_prefix).resolve().is_relative_to(Path("/opt/homebrew/Cellar")):
        profile += '\n(allow file-read-metadata (literal "/opt") (literal "/opt/homebrew") (literal "/opt/homebrew/opt"))'
        version = f"{sys.version_info.major}.{sys.version_info.minor}"
        interpreter = f"python@{version}/bin/python{version}"
        dependencies = (
            interpreter,
            "sqlite/lib/libsqlite3.dylib",
            "openssl@3/lib/libssl.3.dylib",
            "openssl@3/lib/libcrypto.3.dylib",
            "xz/lib/liblzma.5.dylib",
            "zstd/lib/libzstd.1.dylib",
        )
        for i, dep in enumerate(dependencies):
            lib = Path("/opt/homebrew/opt") / dep
            if lib.is_file() and lib.resolve().is_relative_to(Path("/opt/homebrew/Cellar")):
                if dep == interpreter:
                    for k, root in enumerate((lib.parents[1], lib.parents[1].resolve())):
                        args += ["-D", f"PY{k}={root}"]
                        profile += f'\n(allow file-read* (subpath (param "PY{k}")))'
                for j, path in enumerate(
                    (lib, lib.resolve(), lib.parent.resolve() / lib.name, lib.parents[1])
                ):
                    args += ["-D", f"LIB{i}_{j}={path}"]
                    profile += f'\n(allow file-read* (literal (param "LIB{i}_{j}")))'
    for i, parent in enumerate(parents):
        key = f"P{i}"
        args += ["-D", f"{key}={parent}"]
        profile += f'\n(allow file-read-metadata (literal (param "{key}")))'
    for key, root in roots.items():
        args += ["-D", f"{key}={Path(root).resolve()}"]
    return [*args, "-p", profile, *command]


class RemoteNode:
    def __init__(self, world, name, shims):
        self.name = name
        home = local_path(world, "home/remote-nodes", name)
        self.codex = local_path(world, "home/remote-nodes", name, "codex-home")
        self.cwd = local_path(world, "home/remote-nodes", name, "工作区 Project A")
        temp = local_path(world, "tmp", "remote", name, uuid.uuid4().hex)
        state = temp / "state"
        self.ready = state / "daemon.json"
        for folder in (self.codex, self.cwd, state):
            folder.mkdir(mode=0o700, parents=True, exist_ok=True)
        initial_thread = None
        if not any((self.codex / "sessions").rglob("rollout-*.jsonl")):
            receipt = inject_local_source(
                world, "remote-codex", {"node": name, "text": f"Check the {name} simulator."}
            )
            initial_thread = str(uuid.UUID(receipt["id"]))
        self.media = {}
        for ext, data in {"png": PNG, "mp4": MP4, "wav": wav_bytes(pcm("normal", 16000), 16000)}.items():
            path = local_path(world, self.cwd, f"样例 media.{ext}")
            if not path.exists():
                private_write(path, data)
            if initial_thread:
                attachment = local_path(
                    world, self.codex, "attachments", initial_thread, "样例 media", path.name
                )
                if not attachment.exists():
                    private_write(attachment, data)
            self.media[ext] = str(path)
        env = {
            "HOME": str(home),
            "CFFIXED_USER_HOME": str(home),
            "TMPDIR": f"{temp}/",
            "CODEX_HOME": str(self.codex),
            "PATH": f"{shims}:/usr/bin:/bin:/usr/sbin:/sbin",
            "SHELL": "/bin/sh",
            "SIMULATED_REMOTE_NODE": "1",
            "PYTHONDONTWRITEBYTECODE": "1",
            "LANG": "en_US.UTF-8",
        }
        self.pin = None
        self.process = subprocess.Popen(
            node_command(home, temp, shims, state, name),
            cwd=self.cwd,
            env=env,
            start_new_session=True,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )

    def wait(self):
        deadline = time.monotonic() + 8
        while time.monotonic() < deadline:
            if self.process.poll() is not None:
                raise RuntimeError(f"{self.name} daemon exited ({self.process.returncode})")
            if self.ready.is_file():
                self.pin = json.loads(self.ready.read_bytes())
                if self.pin["pid"] != self.process.pid or self.call("identity")["host_id"] != self.name:
                    raise RuntimeError("unexpected node identity")
                return
            time.sleep(0.025)
        raise TimeoutError(f"{self.name} failed to publish its identity")

    def call(self, route, data=None):
        status, _, raw = local_request(
            self.pin["port"], self.pin["auth_token"], "/v1/" + route, data, timeout=1
        )
        if status != 200:
            raise OSError("daemon rejected request")
        return json.loads(raw)

    def close(self):
        # The real daemon deliberately leaves detached owner processes running on exit.
        # Stop them through the authenticated admin path before terminating the daemon.
        try:
            if self.pin and self.process.poll() is None:
                deadline = time.monotonic() + 4
                outstanding = set()
                while time.monotonic() < deadline:
                    active = False
                    for kind in ("agent", "pty"):
                        for session in self.call(kind + "/list")["sessions"]:
                            if session["verdict"] == "exited" or session.get("failure"):
                                continue
                            active = True
                            sid = session["session_id"]
                            if sid not in outstanding and session["verdict"] == "live":
                                self.call(kind + "/stop", {"session_id": sid})
                                outstanding.add(sid)
                    if not active:
                        break
                    time.sleep(0.05)
        except (OSError, http.client.HTTPException, ValueError):
            pass
        finally:
            if self.process.poll() is None:
                self.process.terminate()
                try:
                    self.process.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    self.process.kill()
                    self.process.wait()
            self.ready.unlink(missing_ok=True)


class RemoteCluster:
    def __init__(self, world_dir, shims=None, emit=None):
        self.world = world_dir
        self.shims = shims
        self.emit = emit or (lambda *args, **kwargs: None)
        self.nodes, self.proxies = {}, {}
        self.loop = asyncio.new_event_loop()
        self.thread = threading.Thread(target=self.loop.run_forever, name="sandbox-proxy", daemon=True)
        self.lock = threading.RLock()
        self.closed = False

    def _run(self, coroutine):
        return asyncio.run_coroutine_threadsafe(coroutine, self.loop).result(timeout=6)

    def start(self):
        if self.closed or self.thread.ident is not None:
            raise RuntimeError("cluster already started or closed")
        if not self.shims:
            from .agents import install_shims

            self.shims = install_shims(self.world)
        atexit.register(self.close)
        self.thread.start()
        try:
            for name in NODES:
                self.nodes[name] = RemoteNode(self.world, name, self.shims)
            for name, node in self.nodes.items():
                node.wait()
                proxy = self.proxies[name] = ChaosProxy(name, node.pin["port"], self.emit)
                self._run(proxy.listen())
            return self
        except BaseException:
            self.close()
            raise

    def manifest(self):
        return [
            dict(
                node.pin,
                name=name,
                node=name,
                token=node.pin["auth_token"],
                host=LOOPBACK,
                port=self.proxies[name].port,
                url=f"http://{LOOPBACK}:{self.proxies[name].port}",
                cwd=str(node.cwd),
                codex_home=str(node.codex),
                media=node.media,
            )
            for name, node in self.nodes.items()
        ]

    def status(self):
        return [
            dict(p.status(), name=name, port=p.port, alive=self.nodes[name].process.poll() is None)
            for name, p in self.proxies.items()
        ]

    def chaos(self, node, action, latencyMs=0, durationSec=_DEFAULT_DURATION):
        if durationSec is _DEFAULT_DURATION:
            durationSec = 1 if action == "drop" else 0
        if node not in (*NODES, "all") or action not in ("online", "offline", "latency", "drop"):
            raise ValueError("unknown node or chaos action")
        if (
            type(latencyMs) is not int
            or not 0 <= latencyMs <= 3600000
            or type(durationSec) not in (int, float)
            or not math.isfinite(durationSec)
            or not 0 <= durationSec <= 86400
        ):
            raise ValueError("invalid chaos timing")
        with self.lock:
            if self.closed:
                raise ValueError("cluster closed")
            return [
                self._run(proxy.change(action, latencyMs, durationSec))
                for name, proxy in self.proxies.items()
                if node in ("all", name)
            ]

    def close(self):
        with self.lock:
            if self.closed:
                return
            self.closed = True
            atexit.unregister(self.close)
            try:
                if self.thread.is_alive():
                    for proxy in self.proxies.values():
                        with contextlib.suppress(OSError, TimeoutError):
                            self._run(proxy.close())
                    self.loop.call_soon_threadsafe(self.loop.stop)
                    self.thread.join()
                self.loop.close()
            finally:
                for node in self.nodes.values():
                    node.close()
