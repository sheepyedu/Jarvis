"""Client for ConnectorFilterServer. Match decoded values, return pristine wire lines."""

import http.client
import json
import re
import threading

from . import local_path, local_request, loopback_port, now

MODES = ("allow_all", "drop_sensitive", "drop_all", "offline", "timeout_504")
DEFAULT_KEYWORDS = ("绝密", "工资", "密码", "SECRET_TOKEN", "PRIVATE_")
NDJSON = "application/x-ndjson; charset=utf-8"


def select_records(wire, count, mode, keywords):
    if mode not in MODES[:3] or not 1 <= count <= 256 or not wire.endswith(b"\n"):
        raise ValueError("invalid lease")
    rows = wire.split(b"\n")[:-1]
    if len(rows) != count:
        raise ValueError("record count mismatch")
    mask = []
    kept = []
    for row in rows:
        obj = json.loads(row.decode("utf-8"))
        if not isinstance(obj, dict):
            raise TypeError("object required")
        decoded = json.dumps(obj, ensure_ascii=False).casefold()
        sensitive = any(keyword.casefold() in decoded for keyword in keywords)
        keep = mode == "allow_all" or (mode == "drop_sensitive" and not sensitive)
        mask.append("1" if keep else "0")
        if keep:
            kept.append(row + b"\n")
    return "".join(mask), b"".join(kept)


class PrivacyFilter:
    def __init__(self, world_dir=None, *, url=None, token=None, emit=None, mode="drop_sensitive"):
        self.folder = (
            local_path(world_dir, "home/Library/Application Support/Jarvis/filter") if world_dir else None
        )
        self.fixed = (loopback_port(url), token) if url and token else None
        if not self.fixed and (url or token or not self.folder):
            raise ValueError("provide a world or a loopback URL and client token")
        self.emit = emit or (lambda *args, **kwargs: None)
        self.lock = threading.RLock()
        self.wake = threading.Event()
        self.done = threading.Event()
        self.worker = threading.Thread(target=self._run, name="sandbox-filter", daemon=True)
        self.keywords = DEFAULT_KEYWORDS
        self.counters = {"batches_processed": 0, "records_in": 0, "records_kept": 0, "records_dropped": 0}
        self.state = {"connected": False, "lastPoll": None, "lastError": None, "leases_withheld": 0}
        self.configure(mode)

    def configure(self, mode, sensitiveKeywords=None):
        if mode not in MODES:
            raise ValueError("unknown filter mode")
        with self.lock:
            if sensitiveKeywords is not None:
                if not isinstance(sensitiveKeywords, list) or not all(
                    isinstance(k, str) and k for k in sensitiveKeywords
                ):
                    raise ValueError("expected a list of nonempty keywords")
                self.keywords = tuple(sensitiveKeywords)
            self.mode = mode
            if mode == "offline":
                self.state["connected"] = False
            self.wake.set()
            return self.status()

    def status(self):
        with self.lock:
            return dict(
                mode=self.mode,
                sensitiveKeywords=list(self.keywords),
                **self.state,
                **self.counters,
                counters=self.counters.copy(),
            )

    def start(self):
        self.worker.start()
        return self

    def close(self):
        self.done.set()
        self.wake.set()
        if self.worker.is_alive():
            self.worker.join(4)

    def _endpoint(self):
        if self.fixed:
            return self.fixed
        # Re-read after app startup, server reconfiguration and client token rotation.
        try:
            cfg = json.loads((self.folder / "config-v1.json").read_bytes())
            if not cfg.get("enabled") or cfg.get("host", "127.0.0.1") != "127.0.0.1":
                return None
            token = (self.folder / "client.token").read_text().strip()
            if token:
                return int(cfg["port"]), token
        except FileNotFoundError:
            pass
        return None

    def _run(self):
        while not self.done.is_set():
            self.wake.clear()
            try:
                if self.mode != "offline":
                    self.poll_once()
            except (
                OSError,
                http.client.HTTPException,
                ValueError,
                KeyError,
                TypeError,
                OverflowError,
            ) as exc:
                with self.lock:
                    error = type(exc).__name__
                    if self.state["lastError"] != error:
                        self.emit("filter.error", error=error)
                    self.state.update(connected=False, lastError=error)
            self.wake.wait(0.10 if self.mode != "offline" else 1)

    def poll_once(self):
        if self.mode == "offline" or self.done.is_set():
            return
        target = self._endpoint()
        if not target:
            with self.lock:
                self.state.update(connected=False)
            return
        status, h, wire = local_request(*target, "/v1/filter/batches/next", timeout=1.5, limit=1048576)
        with self.lock:
            self.state.update(
                lastPoll=now(),
                connected=status in (200, 204) and self.mode != "offline",
                lastError=None if status in (200, 204) else f"HTTP {status}",
            )
            if status != 200 or self.done.is_set():
                return
            batch, lease, policy = h["X-Batch"], h["X-Lease"], h["X-Policy"]
            if not batch or not re.fullmatch(r"[\w.-]{1,128}", batch) or not lease or not policy:
                raise ValueError("invalid lease headers")
            count = int(h["X-Count"])
            if self.mode in ("offline", "timeout_504"):
                self.state["leases_withheld"] += 1
                self.emit("filter.withheld", batch=batch, mode=self.mode, count=count)
                return
            mask, subset = select_records(wire, count, self.mode, self.keywords)
            status, _, body = local_request(
                *target,
                f"/v1/filter/batches/{batch}/result",
                subset,
                timeout=1.5,
                headers={"X-Keep": mask, "X-Lease": lease, "X-Policy": policy, "Content-Type": NDJSON},
            )
            if status != 200 or json.loads(body).get("ok") is not True:
                self.state.update(lastError=f"result rejected ({status})")
                self.emit("filter.rejected", batch=batch, status=status)
                return
            kept = mask.count("1")
            self.counters["batches_processed"] += 1
            self.counters["records_in"] += count
            self.counters["records_kept"] += kept
            self.counters["records_dropped"] += count - kept
            self.emit("filter.result", batch=batch, count=count, kept=kept, dropped=count - kept)
