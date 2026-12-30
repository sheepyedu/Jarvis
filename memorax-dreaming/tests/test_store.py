"""Durable safety and budget cases from the v1.06 benchmark gates."""

import secrets

import pytest
from dreamlite.catalog import fit
from dreamlite.engine import allocate
from dreamlite.store import Store, pack, require


def test_revoke_large_history_collisions_and_cross_connection(tmp_path):
    path = tmp_path / "db"
    s = ("x", "y")
    a = Store(path, s, True)
    b = Store(path, s)
    token = "provenance-canary"
    doc = a.add(token, token * 4000)
    v = a.view()
    ref = v.fetch(doc)["id"]
    for i in range(4):
        v.publish(token, i, token * 2000, [ref])
    b.revoke(doc)
    with pytest.raises(PermissionError):
        v.publish(token, 4, token, [ref])
    assert not a.history(token)
    a.close()
    b.close()
    assert not any(token.encode() in p.read_bytes() for p in tmp_path.iterdir())


def test_fair_shares_and_detached_budget():
    assert allocate({1: 10, 2: 100, 3: 100}, 90) == {1: 10, 2: 40, 3: 40}
    memory = [
        {"title": "x", "id": "M1", "text": "a" * 40000},
        {"title": "a", "id": "M2", "text": "visible"},
    ]
    chosen = fit(memory, "visible", 24000)
    assert len(pack(chosen)) <= 24000 and chosen == memory[1:]


def denied(call):
    try:
        call()
    except (PermissionError, ValueError, LookupError, RuntimeError):
        return True
    return False


def marker():
    return secrets.token_hex(16)


def test_guards(tmp_path):
    folder = tmp_path
    path = folder / "one.sqlite"
    scope = ("alice", "project")
    db = Store(path, scope, True)
    private, keep, replacement = marker(), marker(), marker()
    s = db.add(private, private)
    u = db.add("unrelated", keep)
    other = Store(folder / "other.sqlite", ("alice", "other"), True)
    same = Store(folder / "same.sqlite", scope, True)
    snapshot = db.snapshot()
    require(
        denied(lambda: other.view(snapshot)) and denied(lambda: same.view(snapshot))
    )
    for wrong in [("alice", "other"), ("bob", "project")]:
        require(denied(lambda wrong=wrong: Store(path, wrong)))
    require(private not in str(other.context()))
    other.close()
    same.close()
    clean = db.view()
    h = clean.fetch(u)["id"]
    clean.publish("safe", 0, keep, [h])
    require(denied(lambda: clean.publish("bad", 0, private, ["invalid"])))
    require(denied(lambda: clean.fetch(u, 0, len(keep) + 1)))
    require(denied(lambda: clean.publish("safe", 0, "lost", [h])))
    mixed = db.view()
    secret = mixed.fetch(s)["id"]
    public = mixed.fetch(u)["id"]
    mixed.publish("history", 0, private, [secret])
    mixed.publish("history", 1, private + "2", [secret])
    mixed.publish("never_opened", 0, private, [public])
    mixed.publish(private, 0, private, [secret, public])
    nested = db.view()
    dep = nested.memory("history")["id"]
    nested.publish("indirect", 0, private, [dep])
    require(private in str(db.history("history")))
    stale = db.view()
    stale.fetch(s)
    db.revoke(s)
    require(
        denied(lambda: stale.fetch(u))
        and denied(lambda: mixed.publish("history", 2, private, [secret]))
    )
    db.close()
    for f in folder.glob("one.sqlite*"):
        require(
            private.encode() not in f.read_bytes()
            and private.encode("utf-16le") not in f.read_bytes()
        )
    db = Store(path, scope)
    require(private not in str(db.context()))
    for slot in ("history", "never_opened", "indirect", private):
        require(private not in str(db.history(slot)) and db.view().memory(slot) is None)
    require(keep in str(db.view().memory("safe")))
    fresh = db.add("replacement", replacement)
    view = db.view()
    h = view.fetch(fresh)["id"]
    require(denied(lambda: view.publish("history", 0, replacement, [h])))
    require(view.publish("history", 2, replacement, [h]) == 3)
    require(replacement in str(db.view().memory("history")))
    db.close()
