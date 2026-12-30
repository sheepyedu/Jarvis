"""Publish actual provider records through Store.sync and the Swift filter gateway."""

import base64
import json
import socket
import sqlite3
import subprocess
import sys
from contextlib import closing, contextmanager
from datetime import datetime
from email import message_from_bytes, policy
from pathlib import Path
from uuid import UUID, uuid4

from e2e.ax_driver import REPO, ROOT, Loopback
from simulators import private_write

SCENARIO_ID = "02"
SCENARIO_NAME = "Connectors and fail-closed privacy filtering"
WORLD_PRESET = "privacy-filter"
SOURCES = {
    "feishu": "feishu",
    "wecom": "wecom",
    "remote-codex": "codex-remote",
    "codex": "codex",
    "notion": "notion",
    "gmail": "gmail",
}

# Run the production writer in the cloned HOME. Keep the controlling Python
# process independent of the app's bundled Python version and account globals.
SYNC = """
import json, sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
from jarvis_connectors.core import Item, Store
from jarvis_connectors.filter_gate import FilterUnavailableError
source, rows = json.load(sys.stdin)
class Fixture:
    def identity(self):
        return 'e2e-' + source
    def items(self, limit, previous):
        return [Item(**row) for row in rows]
store = Store(Path.home() / 'Library/Application Support/Jarvis/connectors')
try:
    print(json.dumps(store.sync(source + ':e2e', Fixture())))
except FilterUnavailableError as exc:
    print(json.dumps({'refused': True, 'reason': str(exc)}))
"""


def _sync(ctx, source, rows):
    python = REPO / "connectors/.venv/bin/python"
    if not python.is_file():
        python = Path(sys.executable)
    result = subprocess.run(
        [python, "-IB", "-c", SYNC, REPO / "connectors"],
        input=json.dumps([source, rows]),
        env=ctx.env,
        cwd=ctx.world,
        check=False,
        capture_output=True,
        text=True,
        timeout=15,
    )
    if result.returncode:
        raise RuntimeError(f"Connector writer failed: {result.stderr[-1200:]}")
    return json.loads(result.stdout)


def _read(ctx, source):
    store = ctx.support / "connectors/records.sqlite3"
    with closing(sqlite3.connect(store.as_uri() + "?mode=ro", uri=True)) as db:
        return {
            key: json.loads(body)
            for key, body in db.execute(
                "SELECT id,payload FROM records WHERE source=?", (source + ":e2e",)
            )
        }


def _fetch(ctx, hub, source, injected):
    # Resolve the receipt back to the provider. WeCom only exports task titles.
    if source == "feishu":
        items = hub.json("/feishu/im/v1/messages")["data"]["items"]
        values = {
            row["message_id"]: json.loads(row["body"]["content"])["text"]
            for row in items
        }
    elif source == "wecom":
        qr = hub.json("/wecom/qr/create", {})
        token = hub.json("/wecom/qr/confirm", {"qr_id": qr["qr_id"]})["token"]
        feed = Loopback(hub.url, token).json("/wecom/sync")
        values = {row["todo_id"]: row["title"] for row in feed["tasks"]}
    elif source == "notion":
        values = {}
        for receipt, _ in injected:
            page = hub.json(f"/notion/v1/pages/{receipt['id']}/markdown")
            if page["truncated"]:
                raise ValueError("Incomplete Notion fixture")
            values[receipt["id"]] = page["markdown"]
    elif source == "gmail":
        values = {}
        for receipt, _ in injected:
            raw = hub.json(f"/gmail/v1/users/me/messages/{receipt['id']}")["raw"]
            msg = message_from_bytes(
                base64.urlsafe_b64decode(raw), policy=policy.default
            )
            values[receipt["id"]] = msg.get_content().rstrip("\r\n")
    else:
        values = {}
        base = ctx.home / (
            "remote-nodes" if source == "remote-codex" else ".codex/sessions"
        )
        for receipt, _ in injected:
            file = Path(receipt["path"]).resolve()
            if not file.is_relative_to(base.resolve()):
                raise ValueError("Codex receipt escaped the test profile")
            session = None
            for line in file.read_bytes().splitlines():
                obj = json.loads(line)
                if obj["type"] == "session_meta":
                    session = UUID(obj["payload"]["id"]).hex
                if obj["type"] == "response_item":
                    if session != receipt["id"] or obj["payload"]["role"] != "user":
                        raise ValueError("Incorrect Codex session or speaker")
                    values[receipt["id"]] = obj["payload"]["content"][0]["text"]
    rows = []
    for receipt, expected in injected:
        key = receipt["id"]
        ctx.check(
            f"{source} provider returns the injected record",
            values.get(key) == expected,
        )
        rows.append(
            {
                "id": key,
                "updated": datetime.now().astimezone().isoformat(),
                "title": source,
                "body": values[key],
            }
        )
    return rows


def _inject(ctx, source, text, sensitive):
    reply = ctx.inject_message(source, text, title=text, sensitive=sensitive)
    return reply.get("message", reply), text


@contextmanager
def prepare_world(ctx):
    """Hold a previous endpoint open. No credential should ever be sent there."""
    with socket.socket() as old:
        old.bind(("127.0.0.1", 0))
        old.listen()
        old.settimeout(0.05)
        ctx.previous_filter = old
        file = ctx.support / "filter/config-v1.json"
        config = json.loads(file.read_bytes())
        config["port"] = old.getsockname()[1]
        private_write(file, json.dumps(config))
        yield


def run(ctx) -> dict:
    ctx.navigate("connectors")
    hub = Loopback(ctx.subsystems["connectors_url"], None)
    ctx.check(
        "Fail-closed filter is configured in this world",
        json.loads((ctx.support / "filter/config-v1.json").read_bytes())["fail_closed"]
        is True,
    )
    before = ctx.set_filter_mode("drop_sensitive", ["PRIVATE_"])
    ctx.eventually(
        "Swift filter is serving the polling simulator",
        lambda: ctx.sim_status()["privacy_filter"]["connected"],
        12,
    )
    actual = json.loads((ctx.support / "filter/config-v1.json").read_bytes())["port"]
    ctx.check(
        "Only the bound Swift listener receives filter requests",
        actual == ctx.state()["filterPort"]
        and actual != ctx.previous_filter.getsockname()[1]
        and actual
        == json.loads((ctx.support / "filter-config.json").read_bytes())["port"],
    )
    try:
        conn, _ = ctx.previous_filter.accept()
    except (TimeoutError, socket.timeout):  # socket.timeout was distinct on Python 3.9
        ctx.check("No request reached the occupied stale port", True)
    else:
        conn.close()
        ctx.check("No request reached the occupied stale port", False)
    nonce = uuid4().hex[:10]
    snapshots = {}
    for provider, source in SOURCES.items():
        normal = _inject(ctx, provider, f"Review-{provider}-{nonce}", False)
        private = _inject(ctx, provider, f"PRIVATE_{provider}-{nonce}", False)
        marked = _inject(ctx, provider, f"Flagged-{provider}-{nonce}", True)
        rows = _fetch(ctx, hub, provider, [normal, private, marked])
        ctx.check(
            f"{provider} distinct provider receipts", len({r["id"] for r in rows}) == 3
        )
        sync = _sync(ctx, source, rows)
        ctx.check(
            f"{provider} filter publishes exactly one item",
            sync.get("records") == 1,
            sync,
        )
        saved = snapshots[source] = _read(ctx, source)
        ctx.check(
            f"{provider} persists normal data and excludes sensitive data",
            set(saved) == {rows[0]["id"]}
            and saved[rows[0]["id"]]["body"] == normal[1]
            and private[1] not in json.dumps(saved),
        )

    # sandboxd's filter worker consumes GET /v1/filter/batches/next and only
    # emits filter.result after POST /v1/filter/batches/{batch}/result returns 200.
    ctx.eventually(
        "All mixed batches acknowledged",
        lambda: (
            ctx.sim_status()["privacy_filter"]["batches_processed"]
            >= before["batches_processed"] + len(SOURCES)
        ),
    )
    after = ctx.sim_status()["privacy_filter"]
    for key in ("batches_processed", "records_kept", "records_dropped"):
        ctx.metrics[key] = after[key] - before[key]
        ctx.check(
            f"Loopback filter {key} covers every source",
            ctx.metrics[key] == len(SOURCES) * (2 if key == "records_dropped" else 1),
            ctx.metrics[key],
        )
    events = ctx.sim.json("/v1/events")
    events = events if isinstance(events, list) else events["events"]
    leases = {
        e["batch"]
        for e in events
        if e.get("kind") == "filter.result"
        and e.get("kept") == 1
        and e.get("dropped") == 2
    }
    ctx.check(
        "Gateway acknowledges distinct mixed-batch results", len(leases) == len(SOURCES)
    )
    ctx.screenshot("01-filter-online")

    offline = ctx.set_filter_mode("offline")
    ctx.check(
        "Filter client is offline",
        offline["mode"] == "offline" and not offline["connected"],
    )
    retry = {}
    try:
        for provider, source in SOURCES.items():
            probe = _inject(ctx, provider, f"Recover-{provider}-{nonce}", False)
            rows = _fetch(ctx, hub, provider, [probe])
            retry[source] = rows
            result = _sync(ctx, source, rows)
            ctx.check(
                f"{provider} refuses publication without a filter decision",
                result.get("refused"),
                result,
            )
            ctx.check(
                f"{provider} preserves the last approved snapshot when offline",
                _read(ctx, source) == snapshots[source],
            )
        ctx.screenshot("02-filter-offline")
    finally:
        ctx.set_filter_mode("drop_sensitive")

    ctx.eventually(
        "Filter reconnects after outage",
        lambda: ctx.sim_status()["privacy_filter"]["connected"],
        12,
    )
    for source, rows in retry.items():
        status = _sync(ctx, source, rows)
        saved = _read(ctx, source)
        ctx.check(
            f"{source} replay accepts the same record once",
            not status.get("refused")
            and saved.get(rows[0]["id"], {}).get("body") == rows[0]["body"]
            and set(saved) <= set(snapshots[source]) | {rows[0]["id"]},
        )
    ctx.set_filter_mode("drop_all")
    rejected = _inject(ctx, "feishu", f"Blocked-{nonce}", False)
    rows = _fetch(ctx, hub, "feishu", [rejected])
    decision = _sync(ctx, "feishu", rows)
    ctx.check(
        "Drop-all acknowledges a decision without publishing the new message",
        not decision.get("refused") and rows[0]["id"] not in _read(ctx, "feishu"),
    )
    ctx.set_filter_mode("drop_sensitive")
    # Python Store hooks and the Swift registry are separate processes. Cause a
    # fresh Swift event rather than counting unrelated startup events as proof.
    ctx.navigate("jarvis", "chat", newChat=True)
    known_hooks = {row["id"] for row in ctx.hooks()}
    ctx.send_chat("Summarize the public sandbox review.")
    observed = ctx.eventually(
        "JarvisHookRegistry captures a new app-side event",
        lambda: [
            e
            for e in ctx.hooks()
            if e["id"] not in known_hooks and e["kind"].startswith(("chat.", "model."))
        ],
    )
    ctx.eventually(
        "Hook-producing chat finishes", lambda: ctx.state()["pending"] is None, 20
    )
    ctx.check("Assistant reply was saved", ctx.state()["lastEntryRole"] == "assistant")
    ctx.check(
        "Hook summaries contain no private message bodies",
        nonce not in json.dumps(ctx.hooks()),
    )
    ctx.metrics["hook_kinds"] = sorted({e["kind"] for e in observed})
    demo = subprocess.run(
        [
            sys.executable,
            "-B",
            ROOT / "sandbox",
            "inject",
            "filter",
            "--mode",
            "drop_sensitive",
            "--pending",
            "--world",
            ctx.name,
            "--json",
        ],
        capture_output=True,
        timeout=32,
        check=False,
        # The controlling CLI is outside the app's HOME. Pass just the
        # explicit root, never the simulator credential or the host agent env.
        env={"JARVIS_SANDBOX_ROOT": str(ctx.world.parent), "PATH": "/usr/bin:/bin"},
        cwd=ROOT,
    )
    ctx.check(
        "Controller uses the correct world",
        demo.returncode == 0,
        ctx.redact((demo.stderr or demo.stdout).decode(errors="replace")[-300:]),
    )
    submitted = json.loads(demo.stdout)["pending"]
    ctx.check(
        "CLI submits all six preset batches through the verified app",
        set(submitted) == set(SOURCES.values())
        and all(row == {"status": 200, "keep": "10"} for row in submitted.values()),
        submitted,
    )
    return ctx.result()
