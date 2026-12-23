"""Protocol tests, no model/network/real user data access."""

import concurrent.futures
import hashlib
import importlib.util
import tempfile
import uuid
from pathlib import Path

spec = importlib.util.spec_from_file_location(
    "runtime", Path(__file__).resolve().parents[1] / "Resources/JarvisID/runtime.py"
)
service = importlib.util.module_from_spec(spec)
spec.loader.exec_module(service)
a, b, c = ["jarvis_session_id:" + str(uuid.uuid4()) for _ in range(3)]


def test(root):
    endpoint = root / "remote"
    connected = True

    drops = set()

    def transport(host, packet):
        assert host == "dev-fixture"
        if not connected:
            raise ConnectionError()
        response = service.execute(endpoint, packet)
        if packet.get("request") in drops:
            drops.discard(packet["request"])
            assert response["ok"]
            raise ConnectionResetError("Injected loss after commit")
        return response

    def rpc(actor, op, err="", key="", trusted=False, **args):
        packet = {
            "actor": actor,
            "version": 1,
            "args": args,
            "host": trusted,
            "op": op,
            "request": key or str(uuid.uuid4()),
            "remote": "dev-fixture",
        }
        out = service.route(root / "local", packet, transport)
        assert out["ok"] == (not err) and out.get("error", "") == err, (op, out, err)
        return out.get("result", {})

    for who in [a, b, c]:
        rpc(
            who,
            "session.register",
            trusted=True,
            device="Mac" if who != b else "linux",
            title="Shared",
        )
    ids = [
        rpc(
            a,
            "session.bind",
            trusted=True,
            provider="orca",
            environment=env,
            kind="chat",
            native="same",
            generation="1",
        )["jarvisID"]
        for env in ("A", "B", "A")
    ]
    assert ids[0] == ids[2] != ids[1]
    run = rpc(a, "run.create", trusted=True, objective="QA", members=[b, c])["id"]
    rpc(b, "run.use", run=run)
    rpc(c, "run.use", run=run)
    first = rpc(a, "task.create", key="task", spec="Test")
    assert rpc(a, "task.create", key="task", spec="Test")["replayed"]
    rpc(a, "task.create", "request_id_conflict", key="task", spec="Different")
    t = first["id"]
    second = rpc(a, "task.create", spec="Review", depends=[t])["id"]
    rpc(a, "worker.start", "dependencies", task=second, to=c)
    gate = rpc(a, "gate.create", task=t, question="Proceed?")
    rpc(a, "worker.start", "dependencies", task=t, to=b)
    rpc(c, "gate.resolve", "forbidden", id=gate["id"], decision="approved", reason="no")
    rpc(a, "gate.resolve", id=gate["id"], decision="approved", reason="ok")
    attempt = rpc(a, "worker.start", task=t, to=b)["id"]
    assert rpc(b, "check", peek=True)["items"][0]["dispatch"] == attempt
    assert rpc(b, "check")["items"][0]["dispatch"] == attempt
    assert not rpc(b, "check")["items"]
    rpc(b, "worker.accept", dispatch=attempt)
    rpc(b, "task.update", dispatch=attempt, task=t, note="Running")
    assert not rpc(a, "check")["items"]
    prompt = rpc(b, "worker.prompt", dispatch=attempt, question="approve")["prompt"]
    rpc(
        a, "approve", "forbidden", dispatch=attempt, prompt=prompt, reason="not trusted"
    )
    rpc(c, "approve", "forbidden", trusted=True, dispatch=attempt, prompt=prompt, reason="not owner")
    yes = rpc(a, "approve", key="yes", trusted=True, dispatch=attempt, prompt=prompt, reason="once")
    assert yes["decision"] == "approve" and yes["state"] == "running"
    assert rpc(a, "approve", key="yes", trusted=True, dispatch=attempt, prompt=prompt, reason="once")["replayed"]
    next_prompt = rpc(b, "worker.prompt", dispatch=attempt, question="new")
    assert next_prompt["decision"] is None and next_prompt["reason"] is None
    rpc(a, "approve", "forbidden", trusted=True, dispatch=attempt, prompt=prompt, reason="old")
    prompt = next_prompt["prompt"]
    denied = rpc(a, "deny", trusted=True, dispatch=attempt, prompt=prompt, reason="owner choice")
    assert denied["decision"] == "deny"
    rpc(a, "approve", "forbidden", trusted=True, dispatch=attempt, prompt=prompt, reason="settled")
    print("PASS one-time owner approval, stale decisions, idempotent replay and explicit denial")
    rpc(a, "worker.stop", dispatch=attempt)
    retry = rpc(a, "worker.start", task=t, to=b, retry_of=attempt)["id"]
    rpc(
        b,
        "worker.done",
        "old_attempt",
        dispatch=attempt,
        status="completed",
        result="late",
    )
    rpc(b, "worker.accept", dispatch=retry)
    rpc(b, "worker.done", dispatch=retry, status="completed", result="PASS")
    rpc(
        b,
        "worker.done",
        "already_settled",
        dispatch=retry,
        status="completed",
        result="again",
    )
    assert rpc(a, "check")["items"][0]["dispatch"] == retry
    assert rpc(a, "task.list")["items"][1]["status"] == "ready"
    rpc(a, "worker.release", dispatch=retry)
    main = rpc(a, "task.create", spec="parent")["id"]
    outer = rpc(a, "worker.start", task=main, to=b, memory_scope="combined")["id"]
    rpc(b, "worker.accept", dispatch=outer, effective_scope="work")
    hidden = rpc(c, "doc.create", trusted=True, title="third party", members=[b])["id"]
    assert hidden not in str(rpc(b, "doc.list", assignment=outer))
    rpc(b, "doc.read", "forbidden", doc=hidden, assignment=outer)
    rpc(c, "task.create", "forbidden", parent=outer, spec="wrong identity")
    child = rpc(b, "task.create", parent=outer, spec="nested")["id"]
    rpc(
        b,
        "worker.start",
        "outside_memory_grant",
        task=child,
        to=c,
        parent=outer,
        memory_scope="combined",
    )
    rpc(
        b,
        "worker.start",
        "delegation_cycle",
        task=child,
        to=a,
        parent=outer,
        memory_scope="work",
    )
    sub = rpc(b, "worker.start", task=child, to=c, parent=outer, memory_scope="work")[
        "id"
    ]
    rpc(c, "worker.accept", dispatch=sub, effective_scope="work")
    rpc(c, "worker.done", dispatch=sub, status="completed", result="nested result")
    assert (
        rpc(b, "worker.children", dispatch=outer)["items"][0]["output"]
        == "nested result"
    )
    assert rpc(b, "inbox")["items"][-1]["dispatch"] == sub
    assert rpc(a, "inbox")["items"][-1]["dispatch"] == sub
    rpc(b, "worker.done", dispatch=outer, status="completed", result="parent completed")
    rpc(b, "task.create", "forbidden", parent=outer, spec="after parent ended")
    rpc(b, "doc.read", "forbidden", doc=hidden, assignment=outer)
    rpc(c, "doc.member", trusted=True, doc=hidden, member=b, role="removed")
    print(
        "PASS nested delegation, caller binding, recipient and coordinator receipts, cycles, scope and document isolation"
    )
    # Explicit failures from earlier negative tests must be actionable, not re-sent.
    conflicts = rpc(b, "sync.list")["items"]
    assert len(conflicts) == 2 and all(item["conflict"] for item in conflicts)
    for item in conflicts:
        rpc(b, "sync.drop", id=item["id"], trusted=True)
    # Commit, lose acknowledgement, recreate local and remote SQLite connections.
    replay_task = rpc(a, "task.create", spec="Lost result")["id"]
    worker = rpc(
        a, "worker.start", task=replay_task, to=b, memory_scope="work", key="start-test"
    )["id"]
    assert rpc(a, "request.show", id="start-test")["receipt"]["id"] == worker
    for i in range(106):
        rpc(a, "send", to=b, text=str(i))
    assert all(m.get("dispatch") != worker for m in rpc(b, "inbox")["items"])
    assert rpc(b, "worker.next", **{"from": a})["items"][0]["dispatch"] == worker
    rpc(
        b,
        "worker.accept",
        "outside_memory_grant",
        dispatch=worker,
        effective_scope="combined",
    )
    rpc(b, "worker.accept", dispatch=worker, effective_scope="work")
    assert not rpc(b, "worker.next", **{"from": a})["items"]
    drops.add("receipt-test")
    assert (
        rpc(
            b,
            "worker.done",
            dispatch=worker,
            result="stable",
            key="receipt-test",
            status="completed",
            trusted=True,
        )["status"]
        == "pending"
    )
    assert len(rpc(b, "sync.list")["items"]) == 1
    assert rpc(b, "sync.flush", trusted=True) == {"pending": 0, "conflicts": 0}
    assert (
        len([m for m in rpc(a, "inbox")["items"] if m.get("dispatch") == worker]) == 1
    )
    test_id = rpc(a, "task.create", spec="cancel test")["id"]
    first_id = rpc(a, "worker.start", task=test_id, to=b)["id"]
    rpc(b, "worker.accept", dispatch=first_id)
    connected = False
    assert (
        rpc(
            b,
            "worker.done",
            dispatch=first_id,
            status="completed",
            result="stale",
            trusted=True,
        )["status"]
        == "pending"
    )
    connected = True
    rpc(a, "worker.stop", dispatch=first_id)
    retry_id = rpc(a, "worker.start", task=test_id, to=b, retry_of=first_id)["id"]
    assert rpc(b, "sync.flush", trusted=True) == {"pending": 0, "conflicts": 0}
    assert rpc(a, "worker.show", dispatch=retry_id)["state"] == "queued"
    assert not rpc(a, "worker.show", dispatch=first_id).get("stopConfirmed")
    rpc(a, "worker.stop", dispatch=retry_id)
    print(
        "PASS 106-message backlog, narrower access, loss after commit, offline callback, stale result fence"
    )
    question = rpc(c, "ask", text="next?")
    rpc(a, "reply", id=question["id"], text="review")
    assert rpc(c, "check")["items"][0]["parent"] == question["id"]
    print(
        "PASS route binding, run, dependencies, approval, retry, stale attempt, receipts, question, silent progress"
    )

    doc = rpc(
        a, "doc.create", trusted=True, members=[b, c], readers=[c], title="Roadmap"
    )["id"]
    rpc(c, "doc.update", "forbidden", doc=doc, body="not allowed")
    rpc(a, "doc.update", doc=doc, section="UI", body="draft", key="one")
    assert rpc(a, "doc.update", doc=doc, section="UI", body="draft", key="one")[
        "replayed"
    ]
    before = rpc(b, "doc.read", doc=doc)
    assert before["through"] == 1 and before["unread"] == 1
    rpc(a, "doc.update", doc=doc, section="UI", base=1, body="ready")
    rpc(b, "doc.ack", "not_fetched", doc=doc, through=2)
    assert rpc(b, "doc.ack", doc=doc, through=1)["unread"] == 1
    assert next(x for x in rpc(c, "doc.list")["items"] if x["id"] == doc)["unread"] == 2
    with concurrent.futures.ThreadPoolExecutor(2) as pool:
        same = list(
            pool.map(
                lambda who: rpc(
                    who, "doc.update", doc=doc, section="UI", base=2, body=who
                ),
                [a, b],
            )
        )
        assert sorted(x["status"] for x in same) == ["conflict", "saved"]
        separate = list(
            pool.map(
                lambda who: rpc(who, "doc.update", doc=doc, section=who, body="ok"),
                [a, b],
            )
        )
        assert sorted(x["rev"] for x in separate) == [4, 5]
    assert not rpc(c, "check")["items"]
    connected = False
    assert rpc(c, "doc.list", trusted=True)["offline"]
    assert (
        rpc(b, "doc.update", doc=doc, section="offline", body="pending")["status"]
        == "pending"
    )
    connected = True
    assert rpc(b, "doc.list")["items"][0]["rev"] == 6
    rpc(a, "doc.member", trusted=True, doc=doc, member=c, role="removed")
    rpc(c, "doc.read", "forbidden", doc=doc)
    print(
        "PASS independent readers, ack race, silent edits, concurrency, conflict, outbox, offline cache, revocation"
    )

    private = rpc(a, "doc.create", trusted=True, title="SENSITIVE NAME", members=[b])[
        "id"
    ]
    rpc(a, "doc.update", doc=private, body="SENSITIVE BODY", section="internal")
    human = rpc(b, "doc.read", doc=private, trusted=True, reader="person", after=0)
    assert human["unread"] == 1 and human["through"] == 1
    rpc(b, "doc.ack", doc=private, trusted=True, reader="person", through=1)
    rpc(b, "doc.read", "forbidden", doc=private, reader="person")
    rpc(b, "doc.ack", "not_fetched", doc=private, through=1)
    rpc(b, "doc.read", doc=private, trusted=True, reader="export", after=0)
    rpc(b, "doc.ack", "not_fetched", doc=private, through=1)
    assert (agent := rpc(b, "doc.read", doc=private, after=0, trusted=True))[
        "unread"
    ] == 1 and agent["userUnread"] == 0
    rpc(b, "doc.ack", doc=private, through=1)
    rpc(
        a,
        "doc.member",
        "review_required",
        doc=private,
        member=c,
        role="read",
        trusted=True,
    )
    rpc(
        a,
        "doc.publish",
        "review_required",
        trusted=True,
        doc=private,
        member=c,
        title="Copy",
        section="Status",
        body="public",
        role="read",
        through=0,
    )
    published = rpc(
        a,
        "doc.publish",
        trusted=True,
        doc=private,
        member=c,
        title="Copy",
        section="Status",
        body="public",
        role="read",
        through=1,
    )
    assert published["id"] != private and "SENSITIVE" not in str(published)
    public = rpc(c, "doc.read", doc=published["id"])
    assert (
        public["rev"] == 1
        and public["changes"][0]["body"] == "public"
        and not public["attachments"]
    )
    assert (
        "SENSITIVE" not in str(public)
        and b not in str(public)
        and private not in str(public)
    )
    rpc(c, "doc.read", "forbidden", doc=private)
    rpc(
        c,
        "doc.update",
        "forbidden",
        doc=published["id"],
        section="Status",
        body="blocked",
        base=1,
    )
    original = rpc(
        b,
        "doc.update",
        doc=private,
        body="SENSITIVE DRAFT",
        section="internal",
        base=0,
        key="stale-change",
    )
    assert original["status"] == "conflict"
    assert rpc(b, "request.show", id="stale-change")["receipt"] == original
    rpc(a, "doc.member", trusted=True, doc=private, member=b, role="removed")
    rpc(b, "request.show", "forbidden", id="stale-change")
    rpc(b, "doc.list", trusted=True)
    connected = False
    rpc(
        b,
        "doc.read",
        "delivery_unconfirmed",
        doc=private,
        reader="person",
        after=0,
        trusted=True,
    )
    connected = True
    rpc(
        a,
        "doc.member",
        trusted=True,
        doc=private,
        member=b,
        role="write",
        reviewed_through=1,
    )
    rpc(b, "request.show", "forbidden", id="stale-change")
    rpc(b, "doc.ack", "not_fetched", doc=private, through=1)
    print(
        "PASS UI, export and agent cursors, reviewed publication, revoke, cache and re-grant boundaries"
    )
    path = root / "fixture.bin"
    path.write_bytes(bytes(range(256)) * 1500)
    answer = service.execute(
        endpoint,
        {
            "actor": a,
            "version": 1,
            "host": True,
            "op": "attachment.add",
            "args": {"doc": doc, "path": str(path)},
            "request": str(uuid.uuid4()),
        },
    )
    file = answer["result"]["section"]
    rpc(a, "send", "forbidden", text="file", to=c, attachments=[file])
    rpc(a, "send", text="file", to=b, attachments=[file])
    buf = bytearray()
    while len(buf) < path.stat().st_size:
        result = rpc(
            b, "attachment.read", trusted=True, doc=doc, id=file, offset=len(buf)
        )
        buf.extend(service.base64.b64decode(result["chunk"]))
    assert (
        hashlib.sha256(buf).hexdigest() == result["sha256"] and buf == path.read_bytes()
    )
    revoked_task = rpc(a, "task.create", spec="file task")["id"]
    blocked = rpc(a, "worker.start", task=revoked_task, to=b, attachments=[file])["id"]
    ordinary = rpc(a, "task.create", spec="ordinary")["id"]
    next_id = rpc(a, "worker.start", task=ordinary, to=b)["id"]
    rpc(a, "doc.member", doc=doc, member=b, role="removed", trusted=True)
    assert rpc(a, "worker.show", dispatch=blocked)["reason"] == "attachment_revoked"
    assert rpc(b, "worker.next", **{"from": a})["items"][0]["dispatch"] == next_id
    rpc(
        a,
        "doc.member",
        doc=doc,
        member=b,
        role="write",
        reviewed_through=7,
        trusted=True,
    )
    assert rpc(a, "worker.show", dispatch=blocked)["state"] == "cancelled"
    print(
        "PASS file access revocation fences just the affected work without blocking the next assignment"
    )
    path.write_bytes(b"changed")
    rpc(b, "attachment.read", "file_changed", trusted=True, doc=doc, id=file)
    rpc(b, "session.revoke", trusted=True)
    assert rpc(a, "worker.show", dispatch=next_id)["reason"] == "session_expired"
    rpc(b, "doc.read", "session_expired", doc=doc)
    print(
        "PASS attachment access, multi-chunk binary transfer, integrity, file mutation, stale generation"
    )
    import sys

    worker_spec = importlib.util.spec_from_file_location(
        "worker", Path(service.__file__).with_name("worker.py")
    )
    worker = importlib.util.module_from_spec(worker_spec)
    worker_spec.loader.exec_module(worker)
    d = service.fresh("jarvis_session_id")
    bot = worker.Worker(
        endpoint,
        d,
        a,
        root,
        "codex",
        [
            sys.executable,
            "-I",
            "-B",
            "-c",
            "import sys;print('proof-ok' if 'fixture-abc' in sys.stdin.read() else 'bad')",
        ],
    )
    bot.register("Worker fixture")
    rpc(a, "run.create", trusted=True, objective="Regression", members=[d])["id"]
    body = rpc(a, "task.create", spec="fixture-abc")["id"]
    dispatch = rpc(a, "worker.start", task=body, to=d)["id"]
    mail = bot.next_dispatch()
    assert mail["dispatch"] == dispatch
    assert bot.run(mail) == "completed" and bot.next_dispatch() is None
    result = rpc(a, "worker.show", dispatch=dispatch)
    assert result["output"] == "proof-ok" and result["state"] == "completed"
    assert rpc(a, "worker.read", dispatch=dispatch)["output"] == "proof-ok"
    rpc(a, "worker.keep-open", dispatch=dispatch)
    assert rpc(a, "worker.release", dispatch=dispatch)["released"]
    import time

    slow = rpc(a, "task.create", spec="cancel sleep")["id"]
    live = rpc(a, "worker.start", task=slow, to=d)["id"]
    bot.argv = [sys.executable, "-I", "-B", "-c", "import time;time.sleep(15)"]
    with concurrent.futures.ThreadPoolExecutor(1) as pool:
        future = pool.submit(bot.run, bot.next_dispatch())
        for _ in range(80):
            if rpc(a, "worker.show", dispatch=live)["state"] == "running":
                break
            time.sleep(0.05)
        else:
            raise AssertionError("receiver did not start")
        rpc(a, "worker.stop", dispatch=live)
        assert future.result(5) == "cancelled"
    assert rpc(a, "worker.show", dispatch=live)["stopConfirmed"] is True
    lost = rpc(a, "worker.start", task=slow, to=d, retry_of=live)["id"]
    assert not rpc(a, "worker.abandon", dispatch=lost)["stopConfirmed"]
    assert rpc(a, "worker.show", dispatch=lost)["state"] == "abandoned"
    print(
        "PASS actual child process exit confirmation, release, abandonment and retry fence"
    )
    print(
        "PASS isolated foreground worker subprocess, exact sender, report and no duplicate launch"
    )


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as sample:
        test(Path(sample).resolve())
