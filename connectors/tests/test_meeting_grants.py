import json

import pytest

from jarvis_connectors.core import Item, Store
from jarvis_connectors.tencent_meeting import __main__ as tencent
from jarvis_connectors.zoom import __main__ as zoom


@pytest.mark.parametrize("client", [tencent, zoom])
def test_meeting_switches_are_live(tmp_path, client, monkeypatch):
    cache = Store(tmp_path / "connectors")
    folder = tmp_path / "recordings"
    folder.mkdir()
    policy = tmp_path / "jarvis" / "timing-v1.json"
    policy.parent.mkdir()
    calls = []

    def items(self, limit, previous):
        calls.append((self.calendar, self.usage))
        for flag, key in [
            (True, "file-test"),
            (self.calendar, "invite-test"),
            (self.usage, "usage-test"),
        ]:
            if flag:
                yield Item(key, "2026-12-22T12:00:00Z", "test", "")

    monkeypatch.setattr(client.Local, "items", items)
    args = ["sync", "--folder", str(folder), "--calendar", "--usage"]
    if client is zoom:
        args += ["--local"]

    def sync():
        return client.run(client.parser().parse_args(args), db=cache)["records"]

    assert sync() == 3
    policy.write_text(json.dumps({"calendar": {"enabled": False}}))
    source = "zoom-local:default" if client is zoom else "tencent-meeting:default"
    assert not list(cache.search(source, record_id="invite-test"))
    assert {row["id"] for row in cache.search()} == {"file-test", "usage-test"}
    assert sync() == 2 and calls[-1] == (False, True)
    paused = tmp_path / "usage" / "paused"
    paused.parent.mkdir()
    paused.touch()
    assert not list(cache.search(source, record_id="usage-test"))
    assert [row["id"] for row in cache.search(source, limit=1)] == ["file-test"]
    assert sync() == 1 and calls[-1] == (False, False)
    paused.unlink()
    policy.write_text("{")
    assert sync() == 1 and calls[-1] == (False, False)
    policy.write_text(
        json.dumps({"calendar": {"enabled": True}, "usage": {"enabled": True}})
    )
    assert sync() == 3 and calls[-1] == (True, True)
