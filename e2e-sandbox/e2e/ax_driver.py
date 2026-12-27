"""Isolated loopback control of a real JarvisSandbox process and its simulator."""

from __future__ import annotations

import ctypes
import json
import os
import shutil
import signal
import socket
import struct
import subprocess
import sys
import time
from datetime import datetime
from http.client import HTTPException
from pathlib import Path
from urllib import error, parse, request
from uuid import uuid4

ROOT = Path(__file__).resolve().parents[1]
REPO = ROOT.parent
APP = ROOT / ".build/JarvisSandbox.app/Contents/MacOS/JarvisSandbox"
BUNDLE = "local.jarvis.sandbox"
PERMISSIONS = ("notifications", "disk", "calendar", "accessibility", "microphone")
SYSTEM_PATH = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"


class ControlError(RuntimeError):
    def __init__(self, path, status, body):
        self.status, self.body = status, body
        super().__init__(f"{path} returned HTTP {status}: {body[:500]}")


class _NoRedirect(request.HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


class Loopback:
    """Never give a bearer token to a proxy, a redirected URL or an external host."""

    def __init__(self, url, token):
        parts = parse.urlsplit(url)
        if (
            parts.scheme != "http"
            or parts.hostname != "127.0.0.1"
            or not parts.port
            or parts.username is not None
            or parts.password is not None
        ):
            raise ValueError("Expected a loopback control URL with an explicit port")
        self.url = url.rstrip("/")
        self.token = token
        self.opener = request.build_opener(request.ProxyHandler({}), _NoRedirect())

    def open(self, path, data=None, *, headers=None, timeout=8):
        fields = dict(headers or {})
        if self.token:
            fields["Authorization"] = "Bearer " + self.token
        if data is not None and not isinstance(data, bytes):
            data = json.dumps(data, ensure_ascii=False).encode()
            fields["Content-Type"] = "application/json"
        req = request.Request(self.url + path, data=data, headers=fields)
        try:
            return self.opener.open(req, timeout=timeout)
        except error.HTTPError as exc:
            with exc:
                raise ControlError(path, exc.code, exc.read(1024).decode(errors="replace")) from None

    def json(self, path, data=None, *, timeout=8):
        with self.open(path, data, timeout=timeout) as response:
            return json.loads(response.read() or b"{}")


def wait_for(probe, description, timeout=8):
    deadline = time.monotonic() + timeout
    while True:
        value = probe()
        if value:
            return value
        if time.monotonic() >= deadline:
            raise TimeoutError(f"Timed out after {timeout:g}s waiting for {description}")
        time.sleep(0.1)


def _ax_windows(pid):
    """Read only this PID via AX. AXIsProcessTrusted never requests permission."""
    if sys.platform != "darwin":
        return None
    ax = ctypes.CDLL("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices")
    cf = ctypes.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
    ptr, index = ctypes.c_void_p, ctypes.c_long
    ax.AXIsProcessTrusted.restype = ctypes.c_bool
    if not ax.AXIsProcessTrusted():
        return None
    ax.AXUIElementCreateApplication.argtypes = [ctypes.c_int]
    ax.AXUIElementCreateApplication.restype = ptr
    ax.AXUIElementCopyAttributeValue.argtypes = [ptr, ptr, ctypes.POINTER(ptr)]
    cf.CFArrayGetCount.argtypes = [ptr]
    cf.CFArrayGetCount.restype = index
    cf.CFArrayGetValueAtIndex.argtypes = [ptr, index]
    cf.CFArrayGetValueAtIndex.restype = ptr
    cf.CFStringCreateWithCString.argtypes = [ptr, ctypes.c_char_p, ctypes.c_uint32]
    cf.CFStringCreateWithCString.restype = ptr
    cf.CFStringGetCString.argtypes = [ptr, ctypes.c_char_p, index, ctypes.c_uint32]
    cf.CFRelease.argtypes = [ptr]
    utf8 = 0x08000100
    owned = []

    def attribute(element, name):
        key = cf.CFStringCreateWithCString(None, name, utf8)
        owned.append(key)
        result = ptr()
        if ax.AXUIElementCopyAttributeValue(element, key, ctypes.byref(result)):
            return None
        owned.append(result)
        return result

    try:
        app = ax.AXUIElementCreateApplication(pid)
        owned.append(app)
        windows = attribute(app, b"AXWindows")
        if not windows:
            return None
        titles = []
        for i in range(cf.CFArrayGetCount(windows)):
            title = attribute(cf.CFArrayGetValueAtIndex(windows, i), b"AXTitle")
            buf = ctypes.create_string_buffer(2048)
            if title and cf.CFStringGetCString(title, buf, len(buf), utf8):
                titles.append(buf.value.decode(errors="replace"))
            else:
                titles.append("")
        return titles
    finally:
        for value in reversed(owned):
            if value:
                cf.CFRelease(value)


class SandboxSession:
    """One disposable world. Keep evidence outside the world, including failed steps."""

    def __init__(self, preset="fresh", artifact_dir=None, *, keep_world=False):
        self.preset = preset
        self.name = f"e2e-{preset}-{uuid4().hex[:12]}"
        self.artifact_dir = Path(artifact_dir or ROOT / "reports" / self.name).resolve()
        self.keep_world = keep_world
        self.world = None
        self.app_proc = self.sim_proc = self.app = self.sim = None
        self.assertions, self.metrics, self.screenshots = [], {}, {}
        self._closed = False

    def result(self):
        return {
            "assertions": self.assertions,
            "metrics": self.metrics,
            "screenshots": list(self.screenshots),
        }

    def check(self, name, passed, detail=None):
        row = {"name": name, "status": "pass" if passed else "fail"}
        if detail is not None and not passed:
            row["detail"] = str(detail)
        self.assertions.append(row)
        if not passed:
            raise AssertionError(f"{name}: {detail}" if detail else name)

    def skip(self, name, reason):
        self.assertions.append({"name": name, "status": "skip", "detail": reason})

    def eventually(self, name, probe, timeout=8):
        try:
            value = wait_for(probe, name, timeout)
        except TimeoutError as exc:
            self.check(name, False, str(exc))
        self.check(name, True)
        return value

    def _clone(self):
        builder = ROOT / "worlds/builder.py"
        worlds = (
            Path(os.getenv("JARVIS_SANDBOX_ROOT") or "~/Library/Application Support/JarvisSandbox/worlds")
            .expanduser()
            .resolve()
        )
        target = worlds / self.name
        if target.exists() or target.is_symlink():
            raise FileExistsError(target)
        if builder.exists():
            result = subprocess.run(
                [sys.executable, "-B", str(builder), "create", self.name, "--preset", self.preset],
                cwd=ROOT,
                check=True,
                timeout=90,
                capture_output=True,
                text=True,
            )
            if Path(json.loads(result.stdout)["path"]).resolve() != target:
                raise ValueError("Unexpected builder output directory")
            self.world = target
        else:
            # Allow running this file against a standalone populated template tree.
            template = worlds / self.preset
            worlds.mkdir(parents=True, exist_ok=True)
            self.world = target
            if (template / "world.json").is_file():
                if sys.platform == "darwin":
                    subprocess.run(["/bin/cp", "-cR", template, self.world], check=True)
                else:
                    shutil.copytree(template, self.world)
                meta = json.loads((self.world / "world.json").read_text())
            elif self.preset == "fresh":
                self.world.mkdir(mode=0o700)
                meta = {
                    "preset": "fresh",
                    "created_at": datetime.now().astimezone().isoformat(),
                    "description": "Empty standalone world",
                    "default_clock_iso": None,
                    "default_permissions": dict.fromkeys(PERMISSIONS, True),
                }
            else:
                raise FileNotFoundError(f"Missing {builder} and preset template {template}")
            (self.world / "world.json").write_text(json.dumps(dict(meta, name=self.name)))
        self.meta = json.loads((self.world / "world.json").read_text())
        if self.meta["preset"] != self.preset or self.meta["name"] != self.name:
            raise ValueError("World identity did not match the requested clone")
        self.home, self.tmp = self.world / "home", self.world / "tmp"
        self.support = self.home / "Library/Application Support/Jarvis"
        for folder in (self.support, self.tmp, self.home / ".codex", self.home / "Library/Preferences"):
            if self.world.resolve() not in folder.resolve().parents:
                raise ValueError("World contains an external home or tmp symlink")
            folder.mkdir(mode=0o700, parents=True, exist_ok=True)
        self.control_file = self.tmp / "app-control.json"
        self.sim_file = self.tmp / "sandboxd.json"
        for manifest in (self.control_file, self.sim_file):
            manifest.unlink(missing_ok=True)
        # Production defaults to 47890. Never contend with another world or
        # connect to the user's desktop filter at that fixed address.
        config = self.support / "filter/config-v1.json"
        if config.is_file():
            spec = json.loads(config.read_bytes())
            with socket.socket() as listener:
                listener.bind(("127.0.0.1", 0))
                spec["port"] = listener.getsockname()[1]
            for file in (config, self.support / "filter-config.json"):
                if file.is_file():
                    file.write_text(json.dumps(spec))
        if self.keep_world:
            self.metrics["world_path"] = str(self.world)

    def _environment(self):
        # No inherited model credentials, proxies, real profile paths, or agent state.
        env = {k: os.environ[k] for k in ("USER", "LOGNAME", "LANG", "LC_ALL", "SHELL") if k in os.environ}
        env.update(
            PATH=SYSTEM_PATH,
            HOME=str(self.home),
            CFFIXED_USER_HOME=str(self.home),
            TMPDIR=str(self.tmp) + "/",
            CODEX_HOME=str(self.home / ".codex"),
            TZ="Asia/Shanghai",
            JARVIS_WECHAT_DECRYPTED_DIR=str(self.support / "wechat/snapshot"),
            PYTHONDONTWRITEBYTECODE="1",
            PYTHON_KEYRING_BACKEND="keyring.backends.null.Keyring",
            JARVIS_SANDBOX_ROOT=str(self.world.parent),
            JARVIS_SANDBOX="1",
            JARVIS_SANDBOX_WORLD=self.name,
            JARVIS_SANDBOX_AGENT_MODE="sim",
            JARVIS_SANDBOX_HEADLESS="1",
            JARVIS_SANDBOX_CONTROL_PORT="0",
            JARVIS_SANDBOX_CONTROL_FILE=str(self.control_file),
            JARVIS_SANDBOX_PERMS_JSON=json.dumps(self.meta["default_permissions"]),
        )
        iso = self.meta.get("default_clock_iso")
        if iso:
            env["JARVIS_SANDBOX_CLOCK_OFFSET_SEC"] = str(
                datetime.fromisoformat(iso.replace("Z", "+00:00")).timestamp() - time.time()  # noqa: FURB162 - macOS Python 3.9
            )
        return env

    def _spawn(self, cmd, label):
        with (self.tmp / f"{label}.stderr").open("wb") as log:
            return subprocess.Popen(
                cmd,
                env=self.env,
                cwd=self.world,
                start_new_session=True,
                stdin=subprocess.DEVNULL,
                stdout=log,
                stderr=log,
            )

    @staticmethod
    def _manifest(proc, file, deadline):
        while time.monotonic() < deadline:
            if proc.poll() is not None:
                raise RuntimeError(f"{file.name} writer exited ({proc.returncode})")
            try:
                data = json.loads(file.read_text())
                if data.get("token") and 0 < data.get("port", 0) < 65536:
                    return data
            except (FileNotFoundError, json.JSONDecodeError):
                pass
            time.sleep(0.1)
        raise TimeoutError(f"Waiting for {file}")

    def _start(self):
        if not APP.is_file():
            raise FileNotFoundError(f"Build JarvisSandbox.app before running GUI journeys: {APP}")
        self._clone()
        self.env = self._environment()
        self.sim_proc = self._spawn(
            [
                sys.executable,
                "-B",
                str(ROOT / "simulators/control.py"),
                "--world-dir",
                str(self.world),
                "--port",
                "0",
            ],
            "sandboxd",
        )
        manifest = self._manifest(self.sim_proc, self.sim_file, time.monotonic() + 25)
        if manifest.get("pid", self.sim_proc.pid) != self.sim_proc.pid:
            raise RuntimeError("Unexpected sandboxd.json owner")
        self.subsystems = manifest["subsystems"]
        self.sim = Loopback(manifest["url"], manifest["token"])
        self.sim_status()
        shim = Path(self.subsystems["agent_shim_dir"]).resolve()
        if (
            not shim.is_relative_to(self.world)
            or ":" in str(shim)
            or not os.access(shim / "codex", os.X_OK)
        ):
            raise RuntimeError("Missing world-local Codex executable")
        self.env.update(
            JARVIS_SANDBOX_SIM_URL=self.sim.url,
            JARVIS_SANDBOX_SIM_TOKEN=self.sim.token,
            PATH=f"{shim}:{SYSTEM_PATH}",
        )
        started = time.monotonic()
        self.app_proc = self._spawn([str(APP)], "app")
        deadline = started + 25
        control = self._manifest(self.app_proc, self.control_file, deadline)
        if control["pid"] != self.app_proc.pid:
            raise RuntimeError("Unexpected app-control.json owner")
        self.app = Loopback(f"http://127.0.0.1:{control['port']}", control["token"])
        while time.monotonic() < deadline:
            if self.app_proc.poll() is not None:
                raise RuntimeError(f"JarvisSandbox exited ({self.app_proc.returncode})")
            try:
                health = self.app.json("/v1/sandbox/health", timeout=1)
                if health.get("ok") is True:
                    self.health = health
                    break
            except (OSError, HTTPException, ControlError):
                pass
            time.sleep(0.1)
        else:
            raise TimeoutError("JarvisSandbox health did not become ready in 25s")
        self.check(
            "Control server belongs to the isolated app and world",
            health["bundleId"] == BUNDLE
            and health["pid"] == self.app_proc.pid
            and health["world"] == self.name,
        )
        self.metrics["app_startup_ms"] = round((time.monotonic() - started) * 1000)

    def __enter__(self):
        self.artifact_dir.mkdir(parents=True, exist_ok=True)
        if self.preset is None:
            return self
        try:
            self._start()
            return self
        except BaseException as exc:
            diagnostic = ""
            if isinstance(exc, subprocess.CalledProcessError):
                diagnostic = str(exc.stderr or exc.output or "")[-3000:]
            if hasattr(self, "tmp"):
                for label in ("app", "sandboxd"):
                    log = self.tmp / f"{label}.stderr"
                    if log.is_file():
                        tail = log.read_bytes()[-6000:].decode(errors="replace")
                        for client in (self.app, self.sim):
                            if client:
                                tail = tail.replace(client.token, "[redacted]")
                        diagnostic += f"\n{label} stderr:\n{tail or '(empty)'}"
            self.close()
            if not isinstance(exc, Exception):
                raise
            raise RuntimeError(f"{exc}\n{diagnostic}") from exc

    @staticmethod
    def _terminate(proc, client, path):
        if proc is None:
            return
        if proc.poll() is None and client:
            try:
                client.json(path, {}, timeout=2)
            except (OSError, HTTPException, RuntimeError, ValueError, EOFError):
                pass  # A successful shutdown may close the socket before replying.
            try:
                proc.wait(timeout=15 if path == "/v1/shutdown" else 5)
            except subprocess.TimeoutExpired:
                pass
        # Every Popen owns a new process group. Also reap helpers left in that
        # group if the leader exited before acknowledging shutdown.
        for sig in (signal.SIGTERM, signal.SIGKILL):
            try:
                os.killpg(proc.pid, sig)
            except ProcessLookupError:
                break
            try:
                proc.wait(timeout=2)
            except subprocess.TimeoutExpired:
                continue
            if sig == signal.SIGTERM:
                time.sleep(0.1)
        proc.wait(timeout=3)

    def _reap_detached(self):
        # The real daemon gives each owner its own session. If sandboxd dies
        # before its normal shutdown, its process group cannot reap these.
        daemon = str(REPO / "macOS/Resources/JarvisRemote/jarvis_remote_daemon.py")
        state = str(self.tmp / "remote") + "/"
        agent = str(ROOT / "simulators/agents.py") + " " + str(self.world) + " "

        def survivors():
            rows = subprocess.check_output(
                ["/bin/ps", "-axww", "-o", "pid=,pgid=,command="], text=True, errors="replace", timeout=5
            )
            for row in rows.splitlines():
                parts = row.split(None, 2)
                if len(parts) != 3:
                    continue
                pid, group, cmd = parts
                if (f"{daemon} --state {state}" in cmd or agent in cmd) and int(pid) != os.getpid():
                    yield int(pid), int(group)

        for sig in (signal.SIGTERM, signal.SIGKILL):
            remaining = list(survivors())
            if not remaining:
                return
            for pid, group in remaining:
                try:
                    os.kill(-group if pid == group else pid, sig)
                except ProcessLookupError:
                    pass
            time.sleep(0.3)
        if list(survivors()):
            raise RuntimeError("Detached simulator processes survived SIGKILL")

    def close(self):
        if self._closed:
            return
        self._closed = True
        try:
            self._terminate(self.app_proc, self.app, "/v1/sandbox/quit")
        finally:
            try:
                self._terminate(self.sim_proc, self.sim, "/v1/shutdown")
            finally:
                if self.sim_proc is not None:
                    self._reap_detached()
                if self.world and not self.keep_world and self.world.is_dir():
                    shutil.rmtree(self.world)

    def __exit__(self, *_):
        self.close()

    def state(self):
        return self.app.json("/v1/sandbox/state")

    def set_permissions(self, **changes):
        if (
            not changes
            or not changes.keys() <= set(PERMISSIONS)
            or any(type(v) is not bool for v in changes.values())
        ):
            raise ValueError("Expected virtual permission names and boolean values")
        return self.app.json("/v1/sandbox/permissions", changes)

    def set_clock(self, iso=None, **change):
        if iso is not None:
            change["iso"] = iso
        if len(change) != 1 or not change.keys() <= {"iso", "offsetSec", "advanceSec", "reset"}:
            raise ValueError("Expected a single clock change")
        return self.app.json("/v1/sandbox/clock", change)

    def navigate(self, section=None, mode=None, **options):
        if section is not None:
            options["section"] = section
        if mode is not None:
            options["mode"] = mode
        return self.app.json("/v1/sandbox/navigate", options)

    def send_chat(self, text, new_chat=False):
        return self.app.json("/v1/sandbox/chat/send", {"text": text, "newChat": new_chat})

    def voice_event(self, action, event=None):
        return self.app.json("/v1/sandbox/voice/event", {"action": action, "event": event or {}})

    def trigger_dream(self, kind="check"):
        return self.app.json("/v1/sandbox/dream/trigger", {"kind": kind}, timeout=25)

    def notifications(self):
        return self.app.json("/v1/sandbox/notifications")

    def click_notification(self, notification_id):
        return self.app.json("/v1/sandbox/notifications/click", {"id": notification_id})

    def hooks(self):
        events = self.app.json("/v1/sandbox/hooks")
        return events if isinstance(events, list) else events["events"]

    def ax_windows(self):
        try:
            return _ax_windows(self.app_proc.pid)
        except (OSError, AttributeError):
            return None

    def screenshot(self, name):
        if Path(name).name != name:
            raise ValueError("Expected a plain screenshot name")
        path = self.tmp / (name if name.endswith(".png") else name + ".png")
        path.unlink(missing_ok=True)
        time.sleep(0.2)  # Let SwiftUI commit its pending layout transaction.
        reply = self.app.json("/v1/sandbox/screenshot", {"path": str(path)}, timeout=15)
        raw = path.read_bytes()
        width, height = struct.unpack(">II", raw[16:24]) if len(raw) >= 24 else (0, 0)
        self.check(
            f"Retina window capture • {name}",
            reply.get("ok") is True
            and Path(reply["path"]).resolve() == path.resolve()
            and raw.startswith(b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR")
            and raw.endswith(b"\x00\x00\x00\x00IEND\xaeB\x60\x82")
            and len(raw) > 8192
            and (width, height) == (reply["width"], reply["height"])
            and (min(width, height) >= 720 if reply.get("scale") == 2 else min(width, height) >= 800)
            and (max(width, height) >= 800 if reply.get("scale") == 2 else max(width, height) >= 1400)
            and reply.get("scale", 2) == 2,
            (width, height, len(raw)),
        )
        dest = self.artifact_dir / path.name
        shutil.copyfile(path, dest)
        rel = dest.relative_to(self.artifact_dir.parent).as_posix()
        self.screenshots[rel] = [width, height]
        self.metrics["screenshot_pixels"] = self.screenshots
        return dest

    def sim_status(self):
        return self.sim.json("/v1/status")

    def inject_message(self, source, text, *, sender="E2E", title="Sandbox", sensitive=False):
        return self.sim.json(
            "/v1/inject/message",
            {"source": source, "text": text, "sender": sender, "title": title, "sensitive": sensitive},
            timeout=20,
        )

    def set_agent_mode(self, mode="sim", **options):
        return self.sim.json("/v1/agents/mode", {"mode": mode, **options})

    def set_remote_chaos(self, node, action, *, latency_ms=0, duration_sec=0):
        return self.sim.json(
            "/v1/remote/chaos",
            {"node": node, "action": action, "latencyMs": latency_ms, "durationSec": duration_sec},
        )

    def set_filter_mode(self, mode, sensitive_keywords=None):
        payload = {"mode": mode}
        if sensitive_keywords is not None:
            payload["sensitiveKeywords"] = sensitive_keywords
        return self.sim.json("/v1/filter/mode", payload)

    def voice_clip(self, scenario, text=""):
        return self.sim.json("/v1/voice/clip", {"scenario": scenario, "text": text})
