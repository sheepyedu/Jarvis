"""Isolated loopback control of a real JarvisSandbox process and its simulator."""

from __future__ import annotations

import ctypes
import hashlib
import json
import os
import plistlib
import re
import signal
import stat
import struct
import subprocess
import sys
import time
import zlib
from contextlib import ExitStack
from http.client import HTTPException
from pathlib import Path
from types import SimpleNamespace
from urllib import error, request
from uuid import uuid4

from simulators import loopback_port, private_write
from worlds import builder, launch

ROOT = Path(__file__).resolve().parents[1]
REPO = ROOT.parent
APP = ROOT / ".build/JarvisSandbox.app/Contents/MacOS/JarvisSandbox"
BUNDLE = "local.jarvis.sandbox"
PERMISSIONS = ("notifications", "disk", "calendar", "accessibility", "microphone")


def valid_png(raw):
    if not raw.startswith(b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR"):
        return False
    index = 8
    pixels = False
    while index + 12 <= len(raw):
        size, tag = struct.unpack_from(">I4s", raw, index)
        end = index + 8 + size
        if (
            end + 4 > len(raw)
            or zlib.crc32(memoryview(raw)[index + 4 : end])
            != struct.unpack_from(">I", raw, end)[0]
        ):
            return False
        index = end + 4
        if tag == b"IDAT" and size:
            pixels = True
        if tag == b"IEND":
            return pixels and not size and index == len(raw)
    return False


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
        self.url = f"http://127.0.0.1:{loopback_port(url)}"
        self.token = token
        self.opener = request.build_opener(request.ProxyHandler({}), _NoRedirect())

    def open(self, path, data=None, *, headers=None, timeout=8):
        if (
            not path.startswith("/")
            or path.startswith("//")
            or any(ord(c) < 32 for c in path)
        ):
            raise ValueError("Expected an absolute local control path")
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
                raise ControlError(
                    path, exc.code, exc.read(1024).decode(errors="replace")
                ) from None

    def json(self, path, data=None, *, timeout=8):
        with self.open(path, data, timeout=timeout) as response:
            body = response.read(16 * 1024 * 1024 + 1)
            if len(body) > 16 * 1024 * 1024:
                raise ValueError("Control response too large")
            return json.loads(body or b"{}")


def wait_for(probe, description, timeout=8):
    deadline = time.monotonic() + timeout
    while True:
        value = probe()
        if value:
            return value
        if time.monotonic() >= deadline:
            raise TimeoutError(
                f"Timed out after {timeout:g}s waiting for {description}"
            )
        time.sleep(0.1)


def _ax_windows(pid):
    """Read only this PID via AX. AXIsProcessTrusted never requests permission."""
    if sys.platform != "darwin":
        return None
    ax = ctypes.CDLL(
        "/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices"
    )
    cf = ctypes.CDLL(
        "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation"
    )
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
        elements = [cf.CFArrayGetValueAtIndex(windows, i) for i in range(cf.CFArrayGetCount(windows))]
        # Headless windows may be omitted from AXWindows while still being
        # the launched process's AXMainWindow. Read the same native AX title.
        if not elements:
            main = attribute(app, b"AXMainWindow")
            if main:
                elements.append(main)
        titles = []
        for element in elements:
            title = attribute(element, b"AXTitle")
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
        self._leases = ExitStack()
        self._world_id = None
        self._secrets = set()
        self.release_app = None
        self.prepare_world = None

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
        self.world = builder.create_world(self.name, self.preset, temporary=True)
        self.meta = builder.metadata(self.world)
        self._world_id = self.meta["world_id"]
        if self.meta["preset"] != self.preset or self.meta["name"] != self.name:
            raise ValueError("World identity did not match the requested clone")
        self.home, self.tmp = self.world / "home", self.world / "tmp"
        self.support = self.home / builder.SUPPORT
        self.control_file = self.tmp / "app-control.json"
        self.sim_file = self.tmp / "sandboxd.json"
        if self.keep_world:
            self.metrics["world_path"] = str(self.world)
        self.env = self._leases.enter_context(
            launch.lease(
                self.world,
                SimpleNamespace(real_agent=False, headless=True),
                expected_id=self._world_id,
            )
        )

    def redact(self, text):
        for secret in self._secrets:
            if secret:
                text = text.replace(secret, "[redacted]")
        return re.sub(
            r"(?i)(bearer\s+|[\"']?(?:[\w-]*token|password|secret)[\"']?\s*[:=]\s*[\"']?)[^\s\",'}]+",
            r"\1[redacted]",
            text,
        )

    def _spawn(self, cmd, label):
        path = self.tmp / f"{label}.stderr"
        private_write(path, b"")
        with os.fdopen(os.open(path, os.O_WRONLY | os.O_NOFOLLOW), "wb") as log:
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
                data = builder.read_json(file)
                if (
                    not isinstance(data, dict)
                    or data.get("pid") != proc.pid
                    or not isinstance(data.get("token"), str)
                    or not 16 <= len(data["token"]) <= 256
                    or type(data.get("port")) is not int
                    or not 0 < data["port"] < 65536
                    or file.stat().st_mode & 0o077
                ):
                    raise RuntimeError(f"Invalid or unowned {file.name}")
                return data
            except (FileNotFoundError, json.JSONDecodeError):
                pass
            time.sleep(0.1)
        raise TimeoutError(f"Waiting for {file}")

    def _start(self):
        if not APP.is_file():
            raise FileNotFoundError(
                f"Build JarvisSandbox.app before running GUI journeys: {APP}"
            )
        self._clone()
        # Non-report journeys model a returning user who already saw last
        # week's seeded report. This avoids a time-dependent overlay on the
        # controls being inspected. Never change a manually launched world.
        if self.preset in {"daily-rich", "remote-cluster", "privacy-filter"}:
            desktop = self.support / "desktop"
            weeks = list((desktop / "briefings-v1").glob("????-??-??-weekly.json"))
            if len(weeks) != 1:
                raise ValueError("Missing or ambiguous weekly fixture")
            file = self.home / builder.PLIST
            prefs = plistlib.loads(file.read_bytes())
            # Foundation may shorten /private/tmp or /private/var in home URLs.
            aliases = {str(desktop)}
            if str(desktop).startswith(("/private/tmp/", "/private/var/")):
                aliases.add(str(desktop).removeprefix("/private"))
            for alias in aliases:
                prefs[
                    "jarvis.weekly.seen." + hashlib.sha256(alias.encode()).hexdigest()
                ] = weeks[0].name[:10]
            private_write(file, plistlib.dumps(prefs))
            self.metrics["previously_read_week"] = weeks[0].name[:10]
        if self.prepare_world:
            self._leases.enter_context(self.prepare_world(self))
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
        if loopback_port(manifest["url"]) != manifest["port"]:
            raise RuntimeError("Unexpected sandboxd.json owner")
        self.subsystems = manifest["subsystems"]
        self.sim = Loopback(manifest["url"], manifest["token"])
        self._secrets.add(self.sim.token)
        self._secrets.update(
            row.get("token", "") for row in self.subsystems.get("remote_nodes", [])
        )
        status = self.sim_status()
        self.check(
            "Simulator is isolated and in simulation mode",
            status.get("pid") == self.sim_proc.pid
            and status.get("world") == self.name
            and status["agents"]["mode"] == "sim",
        )
        shim = Path(self.subsystems["agent_shim_dir"]).resolve()
        if (
            shim != self.tmp / "shims"
            or (shim / "codex").resolve().parent != shim
            or ":" in str(shim)
            or not os.access(shim / "codex", os.X_OK)
        ):
            raise RuntimeError("Missing world-local Codex executable")
        self.env.update(
            JARVIS_SANDBOX_SIM_URL=self.sim.url,
            JARVIS_SANDBOX_SIM_TOKEN=self.sim.token,
            PATH=f"{shim}:{self.env['PATH']}",
        )
        self._launch_app()

    def _launch_app(self):
        started = time.monotonic()
        self.app_proc = self._spawn(launch.app_command(self.world, APP), "app")
        deadline = started + 25
        control = self._manifest(self.app_proc, self.control_file, deadline)
        if control["pid"] != self.app_proc.pid:
            raise RuntimeError("Unexpected app-control.json owner")
        self.app = Loopback(f"http://127.0.0.1:{control['port']}", control["token"])
        self._secrets.add(self.app.token)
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
        self.metrics.setdefault("startup_ms", []).append(
            round((time.monotonic() - started) * 1000)
        )
        self.metrics["app_startup_ms"] = self.metrics["startup_ms"][0]
        self.check(
            "Both control planes agree on the active app",
            self.sim_status()["appConnected"] is True,
        )

    def restart(self):
        """Restart only the app. Keep the world, simulator, and exclusive launch lease."""
        old = self.app_proc
        self._terminate(old, self.app, "/v1/sandbox/quit")
        self._remove_manifest(self.control_file, old)
        self.check(
            "App quits normally before restart", old.returncode == 0, old.returncode
        )
        self.app_proc = self.app = None
        self._launch_app()
        self.check("New app PID in the same world", self.app_proc.pid != old.pid)
        return self.state()

    @staticmethod
    def _remove_manifest(file, proc):
        if proc is None or proc.poll() is None:
            return
        try:
            if builder.read_json(file).get("pid") == proc.pid:
                file.unlink(missing_ok=True)
        except FileNotFoundError:
            pass

    def expect_http(self, name, status, call):
        try:
            call()
        except ControlError as exc:
            self.check(
                name,
                exc.status in ((status,) if isinstance(status, int) else status),
                exc.status,
            )
            return
        self.check(name, False, "unexpected success")

    def cancel_chat(self):
        return self.app.json("/v1/sandbox/chat/cancel", {})

    def __enter__(self):
        self.artifact_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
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
                    if log.is_file() and not log.is_symlink():
                        with log.open("rb") as src:
                            src.seek(max(0, os.fstat(src.fileno()).st_size - 6000))
                            tail = src.read(6000).decode(errors="replace")
                        for client in (self.app, self.sim):
                            if client:
                                tail = tail.replace(client.token, "[redacted]")
                        diagnostic += f"\n{label} stderr:\n{tail or '(empty)'}"
            self.close()
            if not isinstance(exc, Exception):
                raise
            raise RuntimeError(self.redact(f"{exc}\n{diagnostic}")) from None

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
                ["/bin/ps", "-axww", "-o", "pid=,pgid=,command="],
                text=True,
                errors="replace",
                timeout=5,
            )
            for row in rows.splitlines():
                parts = row.split(None, 2)
                if len(parts) != 3:
                    continue
                pid, group, cmd = parts
                # Only direct Python argv for this world, never a shell command,
                # log viewer or another process embedding a launch command.
                py = re.match(
                    r"^(?:[^ ]*/)?(?:python(?:3(?:\.\d+)?)?|Python) (?:-[IBuE]+ )*", cmd
                )
                if (
                    not py
                    or int(group) <= 1
                    or int(group) == os.getpgrp()
                    or int(pid) <= 1
                ):
                    continue
                if (
                    cmd[py.end() :].startswith((f"{daemon} --state {state}", agent))
                    and int(pid) != os.getpid()
                ):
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
            try:
                self._terminate(self.app_proc, self.app, "/v1/sandbox/quit")
            finally:
                self._terminate(self.sim_proc, self.sim, "/v1/shutdown")
        finally:
            try:
                if self.sim_proc is not None:
                    self._reap_detached()
                if (
                    self.world
                    and self._world_id
                    and builder.metadata(self.world)["world_id"] == self._world_id
                ):
                    if self.app_proc:
                        self._remove_manifest(self.control_file, self.app_proc)
                    if self.sim_proc:
                        self._remove_manifest(self.sim_file, self.sim_proc)
            finally:
                self._leases.close()
                if self.world and self._world_id and not self.keep_world:
                    builder.delete_world(self.name, expected_id=self._world_id)

    def __exit__(self, exc_type, exc, tb):
        try:
            if exc is None and self.preset:
                self.check(
                    "Sandbox processes survived the journey",
                    self.app_proc.poll() is None and self.sim_proc.poll() is None,
                )
                self.check(
                    "Control service still responds",
                    self.state()["permissions"].keys() >= set(PERMISSIONS),
                )
        finally:
            self.close()
        if exc is None and self.preset:
            codes = [self.app_proc.returncode, self.sim_proc.returncode]
            self.check("Both processes exited cleanly", codes == [0, 0], codes)
            self.check(
                "World lifecycle finished", self.world.exists() == self.keep_world
            )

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
        if len(change) != 1 or not change.keys() <= {
            "iso",
            "offsetSec",
            "advanceSec",
            "reset",
        }:
            raise ValueError("Expected a single clock change")
        return self.app.json("/v1/sandbox/clock", change)

    def navigate(self, section=None, mode=None, **options):
        if section is not None:
            options["section"] = section
        if mode is not None:
            options["mode"] = mode
        return self.app.json("/v1/sandbox/navigate", options)

    def send_chat(self, text, new_chat=False):
        return self.app.json(
            "/v1/sandbox/chat/send", {"text": text, "newChat": new_chat}
        )

    def voice_event(self, action, event=None):
        return self.app.json(
            "/v1/sandbox/voice/event", {"action": action, "event": event or {}}
        )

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

    def screenshot(self, name, *, surface=None, different_from=None):
        if not re.fullmatch(r"[A-Za-z0-9_-]+(?:\.png)?", name):
            raise ValueError("Expected a plain screenshot name")
        dest = self.artifact_dir / (name if name.endswith(".png") else name + ".png")
        rel = dest.relative_to(self.artifact_dir.parent).as_posix()
        if rel in self.screenshots:
            raise ValueError("Repeated evidence name")
        previous = (
            (self.artifact_dir / (different_from + ".png")).read_bytes()
            if different_from
            else None
        )
        deadline = time.monotonic() + 5
        while True:
            time.sleep(
                0.48
            )  # Wait for the SwiftUI transition before capturing the new surface.
            path = self.tmp / (uuid4().hex + ".png")
            try:
                reply = self.app.json(
                    "/v1/sandbox/screenshot", {"path": str(path)}, timeout=15
                )
                props = path.lstat()
                if (
                    not stat.S_ISREG(props.st_mode)
                    or props.st_nlink != 1
                    or props.st_size > 200_000_000
                ):
                    raise ValueError("Invalid screenshot file")
                raw = path.read_bytes()
            finally:
                path.unlink(missing_ok=True)
            if (not surface or reply.get("surface") == surface) and raw != previous:
                break
            if time.monotonic() >= deadline:
                self.check(
                    f"Expected {surface or 'distinct'} surface for {name}",
                    False,
                    reply.get("surface"),
                )
        width, height = struct.unpack(">II", raw[16:24]) if len(raw) >= 24 else (0, 0)
        mode = reply.get("surface")
        self.check(
            f"Retina window capture • {name}",
            reply.get("ok") is True
            and Path(reply["path"]) == path
            and valid_png(raw)
            and (width, height) == (reply["width"], reply["height"])
            and reply.get("scale") == 2
            and mode in ("main", "sheet")
            and (
                min(width, height) >= 220
                if mode == "sheet"
                else width >= 2040 and height >= 1340
            )
            and len(raw) > 8192,
            (mode, width, height, len(raw)),
        )
        private_write(dest, raw)
        self.screenshots[rel] = [width, height]
        self.metrics["screenshot_pixels"] = self.screenshots
        self.metrics.setdefault("screens", {})[rel] = {
            "surface": mode,
            "sha256": hashlib.sha256(raw).hexdigest(),
        }
        return dest

    def sim_status(self):
        return self.sim.json("/v1/status")

    def inject_message(
        self, source, text, *, sender="E2E", title="Sandbox", sensitive=False
    ):
        return self.sim.json(
            "/v1/inject/message",
            {
                "source": source,
                "text": text,
                "sender": sender,
                "title": title,
                "sensitive": sensitive,
            },
            timeout=20,
        )

    def set_agent_mode(self, mode="sim", **options):
        return self.sim.json("/v1/agents/mode", {"mode": mode, **options})

    def set_remote_chaos(self, node, action, *, latency_ms=0, duration_sec=0):
        return self.sim.json(
            "/v1/remote/chaos",
            {
                "node": node,
                "action": action,
                "latencyMs": latency_ms,
                "durationSec": duration_sec,
            },
        )

    def set_filter_mode(self, mode, sensitive_keywords=None):
        payload = {"mode": mode}
        if sensitive_keywords is not None:
            payload["sensitiveKeywords"] = sensitive_keywords
        return self.sim.json("/v1/filter/mode", payload)

    def voice_clip(self, scenario, text=""):
        return self.sim.json("/v1/voice/clip", {"scenario": scenario, "text": text})
