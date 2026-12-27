"""Client for ConnectorFilterServer. Match decoded values, return pristine wire lines."""

import http.client
import json
import re
import threading

from . import (
    bounded_read,
    local_path,
    local_request,
    loopback_port,
    now,
    private_write,
    strict_json,
)

MODES = ("allow_all", "drop_sensitive", "drop_all", "offline", "timeout_504")
DEFAULT_KEYWORDS = ("绝密", "工资", "密码", "SECRET_TOKEN", "PRIVATE_")
NDJSON = "application/x-ndjson; charset=utf-8"


def source_key(source):
    return {"remote-codex": "codex-remote", "local-codex": "codex", "recording": "just-press-record"}.get(
        source, source
    )


def select_records(wire, count, mode, keywords, sensitive_ids=(), source=None):
    if mode not in MODES[:3] or type(count) is not int or not 1 <= count <= 256 or not wire.endswith(b"\n"):
        raise ValueError("invalid lease")
    rows = wire.split(b"\n")[:-1]
    if len(rows) != count:
        raise ValueError("record count mismatch")
    mask = []
    kept = []
    for row in rows:
        obj = strict_json(row.decode("utf-8"))
        if not isinstance(obj, dict):
            raise TypeError("object required")
        decoded = json.dumps(obj, ensure_ascii=False).casefold()
        payload = obj.get("payload")
        # Some provider formats do not carry a sensitivity field. Keep this
        # metadata in the simulator, never mutate a leased JSONL line.
        owner = source_key(source or obj.get("source"))
        flagged = (owner, str(obj.get("id"))) in sensitive_ids
        sensitive = (
            flagged
            or obj.get("sensitive") is True
            or (isinstance(payload, dict) and payload.get("sensitive") is True)
            or any(keyword.casefold() in decoded for keyword in keywords)
        )
        keep = mode == "allow_all" or (mode == "drop_sensitive" and not sensitive)
        mask.append("1" if keep else "0")
        if keep:
            kept.append(row + b"\n")
    return "".join(mask), b"".join(kept)


class PrivacyFilter:
    def __init__(
        self, world_dir=None, *, url=None, token=None, emit=None, mode="drop_sensitive", verify_port=None
    ):
        self.world = world_dir
        self.verify_port = verify_port
        self.sensitive_ids = set()
        if world_dir:
            try:
                markers = strict_json(bounded_read(self._marker_file(), 8 * 1024 * 1024, credential=True))
            except FileNotFoundError:
                markers = []
            if not isinstance(markers, list):
                raise ValueError("invalid source markers")
            for row in markers:
                if (
                    not isinstance(row, list)
                    or len(row) != 2
                    or row[0] not in ("codex", "codex-remote")
                    or not isinstance(row[1], str)
                    or not re.fullmatch(r"[a-f0-9]{32}", row[1])
                ):
                    raise ValueError("invalid source marker")
                self.sensitive_ids.add(tuple(row))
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

    def _marker_file(self):
        return local_path(self.world, "home/.sandbox-codex-markers.json")

    def mark_sensitive(self, source, record_id):
        with self.lock:
            item = source_key(source), str(record_id)
            # Only local Codex transcripts survive restart without carrying
            # the sensitive flag. Remember IDs outside the node, never text.
            if self.world and item[0] in ("codex", "codex-remote"):
                if not re.fullmatch(r"[a-f0-9]{32}", item[1]):
                    raise ValueError("invalid source marker")
                records = [r for r in self.sensitive_ids if r[0] in ("codex", "codex-remote")]
                raw = json.dumps(sorted([*records, item]))
                if len(raw) > 8 * 1024 * 1024:
                    raise ValueError("too many Codex markers")
                private_write(self._marker_file(), raw)
            self.sensitive_ids.add(item)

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
            cfg = strict_json(bounded_read(local_path(self.world, self.folder, "config-v1.json"), 65536))
            if not isinstance(cfg, dict) or type(cfg.get("enabled")) is not bool:
                raise ValueError("invalid filter configuration")
            if not cfg["enabled"]:
                return None
            port = cfg.get("port")
            if cfg.get("host", "127.0.0.1") != "127.0.0.1" or type(port) is not int or not 0 < port < 65536:
                raise ValueError("invalid filter endpoint")
            # Never present a credential to a stale or not-yet-bound port.
            if self.verify_port is not None and not self.verify_port(port):
                return None
            token = (
                bounded_read(local_path(self.world, self.folder, "client.token"), 4096, credential=True)
                .decode("ascii")
                .strip()
            )
            if not token or not token.isprintable():
                raise ValueError("invalid filter credential")
            return port, token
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
                RecursionError,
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
            for key in ("X-Batch", "X-Lease", "X-Policy", "X-Count", "X-Source"):
                if (
                    len(h.get_all(key, [])) != 1
                    or not h[key]
                    or not h[key].isascii()
                    or not h[key].isprintable()
                ):
                    raise ValueError("invalid lease headers")
            batch, lease, policy = h["X-Batch"], h["X-Lease"], h["X-Policy"]
            if batch in (".", "..") or not re.fullmatch(r"[\w.-]{1,128}", batch):
                raise ValueError("invalid batch ID")
            count = int(h["X-Count"])
            if self.mode in ("offline", "timeout_504"):
                self.state["leases_withheld"] += 1
                self.emit("filter.withheld", batch=batch, mode=self.mode, count=count)
                return
            mask, subset = select_records(
                wire, count, self.mode, self.keywords, self.sensitive_ids, h["X-Source"]
            )
            if self.done.is_set() or target != self._endpoint():
                self.state.update(connected=False, lastError="endpoint changed")
                return
            status, _, body = local_request(
                *target,
                f"/v1/filter/batches/{batch}/result",
                subset,
                timeout=1.5,
                headers={"X-Keep": mask, "X-Lease": lease, "X-Policy": policy, "Content-Type": NDJSON},
            )
            result = strict_json(body) if status == 200 else None
            if not isinstance(result, dict) or result.get("ok") is not True:
                self.state.update(lastError=f"result rejected ({status})")
                self.emit("filter.rejected", batch=batch, status=status)
                return
            kept = mask.count("1")
            self.counters["batches_processed"] += 1
            self.counters["records_in"] += count
            self.counters["records_kept"] += kept
            self.counters["records_dropped"] += count - kept
            self.emit("filter.result", batch=batch, count=count, kept=kept, dropped=count - kept)
