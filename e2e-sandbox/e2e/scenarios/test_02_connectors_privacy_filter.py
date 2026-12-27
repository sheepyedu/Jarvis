"""Publish actual provider records through Store.sync and the Swift filter gateway."""

import json
import sqlite3
import subprocess
import sys
from contextlib import closing
from datetime import datetime
from pathlib import Path
from uuid import uuid4

from e2e.ax_driver import REPO, Loopback

SCENARIO_ID = "02"
SCENARIO_NAME = "Connectors and fail-closed privacy filtering"
WORLD_PRESET = "privacy-filter"
SOURCES = {"feishu": "feishu", "wecom": "wecom", "remote-codex": "codex-remote"}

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
            for key, body in db.execute("SELECT id,payload FROM records WHERE source=?", (source + ":e2e",))
        }


def _fetch(ctx, hub, source, injected):
    # Resolve the receipt back to the provider. WeCom only exports task titles.
    if source == "feishu":
        items = hub.json("/feishu/im/v1/messages")["data"]["items"]
        values = {row["message_id"]: json.loads(row["body"]["content"])["text"] for row in items}
    elif source == "wecom":
        qr = hub.json("/wecom/qr/create", {})
        token = hub.json("/wecom/qr/confirm", {"qr_id": qr["qr_id"]})["token"]
        feed = Loopback(hub.url, token).json("/wecom/sync")
        values = {row["todo_id"]: row["title"] for row in feed["tasks"]}
    else:
        values = {}
        for receipt, _ in injected:
            file = Path(receipt["path"]).resolve()
            if not file.is_relative_to((ctx.home / "remote-nodes").resolve()):
                raise ValueError("Remote Codex receipt escaped the test profile")
            for line in file.read_bytes().splitlines():
                obj = json.loads(line)
                if obj["type"] == "response_item":
                    values[receipt["id"]] = obj["payload"]["content"][0]["text"]
    rows = []
    for receipt, expected in injected:
        key = receipt["id"]
        ctx.check(f"{source} provider returns the injected record", values.get(key) == expected)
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


def run(ctx) -> dict:
    ctx.navigate("connectors")
    hub = Loopback(ctx.subsystems["connectors_url"], None)
    ctx.check(
        "Fail-closed filter is configured in this world",
        json.loads((ctx.support / "filter/config-v1.json").read_bytes())["fail_closed"] is True,
    )
    before = ctx.set_filter_mode("drop_sensitive", ["PRIVATE_"])
    ctx.eventually(
        "Swift filter is serving the polling simulator",
        lambda: ctx.sim_status()["privacy_filter"]["connected"],
        12,
    )
    known_hooks = {row["id"] for row in ctx.hooks()}
    nonce = uuid4().hex[:10]
    snapshots = {}
    for provider, source in SOURCES.items():
        normal = _inject(ctx, provider, f"Review-{provider}-{nonce}", False)
        private = _inject(ctx, provider, f"PRIVATE_{provider}-{nonce}", True)
        rows = _fetch(ctx, hub, provider, [normal, private])
        sync = _sync(ctx, source, rows)
        ctx.check(f"{provider} filter publishes exactly one item", sync.get("records") == 1, sync)
        saved = snapshots[source] = _read(ctx, source)
        ctx.check(
            f"{provider} persists normal data and excludes sensitive data",
            set(saved) == {rows[0]["id"]}
            and saved[rows[0]["id"]]["body"] == normal[1]
            and private[1] not in json.dumps(saved),
        )

    # sandboxd's filter worker consumes GET /v1/filter/batches/next and only
    # emits filter.result after POST /v1/filter/batches/{batch}/result returns 200.
    after = ctx.sim_status()["privacy_filter"]
    for key in ("batches_processed", "records_kept", "records_dropped"):
        ctx.metrics[key] = after[key] - before[key]
        ctx.check(f"Loopback filter {key} covers all three sources", ctx.metrics[key] >= 3)
    events = ctx.sim.json("/v1/events")
    events = events if isinstance(events, list) else events["events"]
    leases = {
        e["batch"]
        for e in events
        if e.get("kind") == "filter.result" and e.get("kept") == 1 and e.get("dropped") == 1
    }
    ctx.check("Gateway acknowledges three distinct mixed-batch results", len(leases) >= 3)
    ctx.screenshot("01-filter-online")

    offline = ctx.set_filter_mode("offline")
    ctx.check("Filter client is offline", offline["mode"] == "offline" and not offline["connected"])
    try:
        for provider, source in SOURCES.items():
            probe = _inject(ctx, provider, f"PRIVATE_offline-{provider}-{nonce}", True)
            rows = _fetch(ctx, hub, provider, [probe])
            result = _sync(ctx, source, rows)
            ctx.check(
                f"{provider} refuses publication without a filter decision", result.get("refused"), result
            )
            ctx.check(
                f"{provider} preserves the last approved snapshot when offline",
                _read(ctx, source) == snapshots[source],
            )
        ctx.screenshot("02-filter-offline")
    finally:
        ctx.set_filter_mode("drop_sensitive")

    # Python Store hooks and the Swift registry are separate processes. Cause a
    # fresh Swift event rather than counting unrelated startup events as proof.
    ctx.navigate("jarvis", "chat", newChat=True)
    ctx.send_chat("Summarize the public sandbox review.")
    observed = ctx.eventually(
        "JarvisHookRegistry captures a new app-side event",
        lambda: [
            e
            for e in ctx.hooks()
            if e["id"] not in known_hooks and e["kind"].startswith(("chat.", "connector.", "model."))
        ],
    )
    ctx.check("Hook summaries contain no private message bodies", "PRIVATE_" not in json.dumps(ctx.hooks()))
    ctx.metrics["hook_kinds"] = sorted({e["kind"] for e in observed})
    return ctx.result()
