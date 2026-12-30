"""One confirmed desktop run. No credentials, provider clients or durable staging."""

from __future__ import annotations

import asyncio
import json
import os
from contextlib import closing

from dreamlite import Track
from dreamlite.store import Store, pack, require

from .ledger import merge

LIMIT = 355_000
CALLS = 48


class Interrupted(Exception):
    """A failed transport, authorization or hook must never cause a writer retry."""


class FlowBridge:
    def __init__(self, exchange, guard):
        self.events = []
        self.exchange = exchange
        self.guard = guard
        self.meter = None
        self.channel = asyncio.Lock()

    async def complete(self, role, instructions, data):
        require(role in ("plan", "write", "follow", "reconcile"))
        prompt = instructions + "\n" + pack(data)
        # Serialize stdio even if the writer schedules sibling waves. No queued
        # request reaches Swift until authorization is checked again.
        async with self.channel:
            self.guard()
            self.meter.debit(role, prompt)
            try:
                result = await self.exchange(role, prompt)
                if not isinstance(result, str) or not result:
                    raise Interrupted
            except (OSError, ValueError, RuntimeError, TypeError, EOFError):
                raise Interrupted from None
            self.guard()
            self.events.append({"role": role})
            return result


def priorities(store):
    """Spend repeat runs on uncovered intervals, with repair coverage kept separate."""
    points = []
    fresh = set()
    revisit = set()
    for n, size, previous, repair, pending in store.db.execute("""
            SELECT d.id,length(body),coverage,repaired,r.source IS NOT NULL
            FROM docs d JOIN membership USING(id) LEFT JOIN repair r ON d.id=r.source
            ORDER BY d.id"""):
        covered = json.loads(repair if pending else previous)
        if not covered and not pending:
            fresh.add(n)
            continue
        gaps = []
        start = 0
        for a, b in covered + [[size, size]]:
            if start < a:
                gaps.append((a - start, (a + start) // 2))
            start = b
        if gaps:
            revisit.add(n)
            points.append((not pending, n, max(gaps)[1]))
    if fresh:
        # Prefer new material to unrelated rereads. Repairs always participate
        # and must be listed on the same, explicit confirmation.
        return fresh, [(n, p) for ordinary, n, p in points if not ordinary]
    return revisit, [(n, p) for _, n, p in sorted(points)]


def publish(store, stage, stamp, stats, floor):
    """Only rows with actual receipts cross from the RAM snapshot to disk."""
    with store.transaction(stamp, advance=True) as db:
        # Repeated runs often emit identical notes. Keep distinct provenance
        # and preserve IDs when a reconciliation references an inserted row.
        known = {
            tuple(row)
            for row in db.execute(
                """SELECT title,body,spans,dependencies FROM memory
                   WHERE body IS NOT NULL AND id NOT IN (SELECT old FROM replaced)"""
            )
        }
        for row in stage.db.execute(
            "SELECT * FROM memory WHERE id>? ORDER BY id", (floor,)
        ):
            signature = tuple(row[3:])
            if not stats["replacements"] and signature in known:
                continue
            known.add(signature)
            db.execute("INSERT INTO memory VALUES(?,?,?,?,?,?,?)", tuple(row))
        for row in stage.db.execute(
            "SELECT * FROM replaced WHERE old>? OR newer>?", (floor, floor)
        ):
            db.execute("INSERT INTO replaced VALUES(?,?)", tuple(row))
        for n, size, previous, progress in list(
            db.execute(
                "SELECT id,length(body),coverage,repaired FROM docs JOIN membership USING(id)"
            )
        ):
            spans = merge(
                json.loads(previous)
                + [[a, b] for k, a, b in stats["intervals"] if k == n]
            )
            repairs = merge(json.loads(progress) + stats["repairs"].get(n, []))
            # Only directly cited receipts since the last invalidation can
            # discharge this source. Previously covered ranges never qualify.
            if repairs == [[0, size]]:
                db.execute("DELETE FROM repair WHERE source=?", (n,))
                repairs = []
            db.execute(
                "UPDATE membership SET coverage=?,repaired=? WHERE id=?",
                (pack(spans), pack(repairs), n),
            )
        db.execute(
            "UPDATE project SET runs=runs+1, calls=?,charged=?",
            (len(stats["sends"]), stats["charged"]),
        )


async def study(library, request, exchange):
    key = request["project"]
    scope = (key, str(os.getuid()))
    with closing(Store(None, scope, True)) as stage:
        return await _study(library, request, exchange, key, scope, stage)


async def _study(library, request, exchange, key, scope, stage):
    with library.lock(), library.open(key) as store:
        library.reconcile(store)
        approved = store.snapshot()
        expected = library.show(store)["sources"]
        require(
            expected
            and request["epoch"] == approved[2]
            and request["confirmed"] == expected
        )
        # Consume the displayed version once, even if a later send fails.
        with store.transaction(approved, advance=True):
            pass
        stamp = store.snapshot()
        store.db.backup(stage.db)
        stage.owner = store.owner
        floor = store.db.execute("SELECT coalesce(max(id),0) FROM memory").fetchone()[0]
        fingerprint = library.fingerprint

    def guard():
        with library.lock(), library.open(key) as current:
            require(fingerprint == library.fingerprint and current.snapshot() == stamp)

    async def send(role, prompt):
        return await exchange(role, prompt, fingerprint)

    backend = FlowBridge(send, guard)
    track = Track(backend, "Flow", (), scope)
    revisit, priority = priorities(stage)
    if not revisit and not priority:
        revisit = {r[0] for r in stage.db.execute("SELECT id FROM docs")}
    async with asyncio.timeout(1200):
        stats = await track.write(
            stage,
            (),
            {
                "calls": CALLS,
                "reads": LIMIT,
                "pure": 24000,
                "revisit": revisit,
                "priority": priority,
            },
        )
    require(stats["nonempty"] > 0)
    with library.lock(), library.open(key) as current:
        require(fingerprint == library.fingerprint)
        publish(current, stage, stamp, stats, floor)
        return library.show(current)
