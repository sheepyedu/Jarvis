import json
import time

from jarvis_connectors.jarvis import timing
from jarvis_connectors.x.engine import Engine


def save(root, data):
    (root / "jarvis").mkdir(exist_ok=True)
    (root / "jarvis/timing-v1.json").write_text(json.dumps(data))


def test_due_schedule_does_not_poll_other_accounts(tmp_path):
    settings = {
        "browser": {"minutes": 37},
        "messages": {"minutes": 0},
        "whatsapp": {"enabled": False},
        "claude": {"minutes": 0},
        "orca": {"minutes": 1, "orcaLink": True},
        "antigravity": {"minutes": 0},
    }
    save(tmp_path, settings)
    seen = []
    members = ["messages", "browser", "whatsapp", "local_agents", "github"]

    def execute(key):
        seen.append(key)
        return {"ok": key != "browser"}

    def run(t):
        return timing.timed(tmp_path, members, execute, lambda: 2000000000 + t)

    assert list(run(0)["sources"]) == ["browser", "orca", "github"]
    assert run(59)["sources"] == {}
    assert list(run(60)["sources"]) == ["orca"]
    assert list(run(1200)["sources"]) == ["orca", "github"]
    assert list(run(2219)["sources"]) == ["orca"]
    assert list(run(2220)["sources"]) == ["browser"]
    assert not any(k in seen for k in ("claude", "messages", "whatsapp", "antigravity"))
    settings["browser"]["minutes"] = 0
    save(tmp_path, settings)
    assert list(run(9000)["sources"]) == ["orca", "github"]
    assert (
        json.loads((tmp_path / "jarvis/background.json").read_text())["sources"][
            "browser"
        ]["at"]
        == 2000002220
    )


def test_mid_batch_choice_manual_timestamp_and_invalid_settings(tmp_path):
    save(tmp_path, {})

    def run(k):
        save(
            tmp_path,
            {"messages": {"minutes": 0}, "browser": {"minutes": 20, "manualAt": 9999}},
        )
        return {"ok": True}

    assert list(
        timing.timed(tmp_path, ["github", "messages", "browser"], run, lambda: 10000)[
            "sources"
        ]
    ) == ["github"]
    assert timing.due(tmp_path, "browser", {}, 11199)
    for v in (True, 10081, -3, "20", [], None):
        save(tmp_path, {"browser": {"minutes": v}})
        assert not timing.due(tmp_path, "browser", {}, 123456)
    (tmp_path / "jarvis/timing-v1.json").write_text("xxx")
    assert not timing.due(tmp_path, "browser", {}, 123456)


def test_x_respects_disabled_manual_and_interval(tmp_path, monkeypatch):
    x = Engine(tmp_path / "x")
    x.bind("alice", ["post", "reply"])
    packet = {
        "op": "observe",
        "account": "alice",
        "category": "post",
        "entries": [{"author": "alice", "kind": "post", "id": "12", "text": "hello"}],
    }
    save(tmp_path, {"x": {"enabled": False}})
    assert x.receive({"op": "probe"})["paused"]
    assert x.receive(packet)["deferred"]
    assert not x.db.exists()
    save(tmp_path, {"x": {"minutes": 0}})
    assert x.receive(packet)["deferred"]
    monkeypatch.setattr("time.time", lambda: 987650)
    save(tmp_path, {"x": {"minutes": 0, "manualAt": 987640}})
    assert not x.receive({"op": "probe"})["paused"]
    assert x.receive(packet)["observed"] == 1
    save(tmp_path, {"x": {"minutes": 15}})
    assert x.receive(packet)["deferred"] and x.delivery("reply")
    save(tmp_path, {"x": {"minutes": -1}})
    assert x.delivery("post")


def test_orca_requires_explicit_user_link(tmp_path):
    for entry in ({}, {"enabled": True}, {"orcaLink": False}, {"orcaLink": "true"},
                  {"enabled": False, "orcaLink": True}):
        save(tmp_path, {"orca": entry})
        assert not timing.due(tmp_path, "orca", {}, 100000)
    save(tmp_path, {"orca": {"orcaLink": True}})
    assert timing.due(tmp_path, "orca", {}, 100000)


def test_default_twenty_minutes_without_overwriting_choices(tmp_path):
    assert timing.DEFAULT_MINUTES == 20
    now = 2_000_000_000
    for saved in (None, {}, {"messages": {"enabled": True, "manualAt": now}}):
        if saved is not None:
            save(tmp_path, saved)
        assert not timing.due(tmp_path, "messages", {"messages": now}, now + 1199)
        assert timing.due(tmp_path, "messages", {"messages": now}, now + 1200)
    assert not timing.due(tmp_path, "messages", {}, now + 1199)
    assert not timing.due(tmp_path, "orca", {}, now + 1200)
    save(tmp_path, {"messages": {"minutes": 0}, "github": {"enabled": False}})
    assert not timing.due(tmp_path, "messages", {}, now + 2400)
    assert not timing.due(tmp_path, "github", {}, now + 2400)


def test_x_limits_each_category_by_default_even_with_no_settings(tmp_path, monkeypatch):
    x = Engine(tmp_path / "x")
    x.bind("alice", ["post", "reply"])
    packet = {
        "op": "observe",
        "account": "alice",
        "category": "post",
        "entries": [{"author": "alice", "kind": "post", "id": "12", "text": "hello"}],
    }
    epoch = 2_000_000_000
    monkeypatch.setattr("jarvis_connectors.x.engine.now", lambda: int(time.time() * 1000))
    monkeypatch.setattr("time.time", lambda: epoch)
    assert x.receive(packet)["observed"] == 1
    assert x.receive(packet)["deferred"] and x.delivery("reply")
    assert not (tmp_path / "jarvis/timing-v1.json").exists()
    save(tmp_path, {"x": {"enabled": True}})
    monkeypatch.setattr("time.time", lambda: epoch + 1199)
    assert x.receive(packet)["deferred"]
    monkeypatch.setattr("time.time", lambda: epoch + 1200)
    assert x.receive(packet)["observed"] == 1
    save(tmp_path, {"x": {"minutes": -1}})
    assert x.receive(packet)["observed"] == 1
