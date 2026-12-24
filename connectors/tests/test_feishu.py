"""No live profiles, network connections or private fixtures."""

import io
import json
import sqlite3
import time
from contextlib import closing

import pytest

from jarvis_connectors.feishu import FeishuConnector, Problem, UserTokenHTTP
from jarvis_connectors.feishu.sync import pages
from jarvis_connectors.feishu.transport import route


class Fake:
    user = "ou_self"
    deleted = False
    fail = False

    def __init__(self):
        self.calls = []

    def identity(self):
        return "cli_demo", self.user, "Me"

    def get(self, path, **params):
        self.calls.append((path, params))
        if path == "chats":
            return {
                "items": [
                    {
                        "chat_id": cid,
                        "chat_mode": mode,
                        "name": cid,
                        "chat_status": "normal",
                        "p2p_target_type": kind,
                    }
                    for cid, mode, kind in [
                        ("oc_a", "p2p", "user"),
                        ("oc_b", "group", None),
                        ("oc_c", "p2p", "bot"),
                    ]
                ]
            }
        if path == "chats/oc_b/members":
            return {"items": [{"member_id": "ou_other", "name": "Peer"}]}
        cid = params.get("container_id")

        def msg(k, kind="text", **overrides):
            return {
                "message_id": k,
                "chat_id": cid,
                "sender": {"id": "ou_self"},
                "msg_type": kind,
                "body": {"content": '{"text":"hello"}'},
                "create_time": "1720000000123",
                **overrides,
            }

        if path == "messages/om_merge":
            return {
                "items": [
                    msg("om_merge", "merge_forward"),
                    msg(
                        "quoted", upper_message_id="om_merge", sender={"id": "ou_other"}
                    ),
                ]
            }
        if path == "messages" and cid == "oc_a":
            if not params.get("page_token"):
                return {
                    "items": [msg("om_a", deleted=self.deleted)],
                    "has_more": True,
                    "page_token": "p2",
                }
            if self.fail:
                raise Problem("network")
            return {"items": [msg("om_merge", "merge_forward", deleted=self.deleted)]}
        if path == "messages" and cid == "oc_b":
            return {
                "items": [msg("om_b", sender={"id": "ou_other"}, thread_id="omt_1")]
            }
        if cid == "omt_1":
            return {"items": [msg("reply", chat_id="oc_b", parent_id="om_b")]}
        raise AssertionError(path)


def test_consent_replay_quotes_and_recall(tmp_path):
    api = Fake()
    c = FeishuConnector(tmp_path, api)
    assert not c.status()["bound"]
    with pytest.raises(Problem, match="choose_all_or_list"):
        c.bind()
    with pytest.raises(Problem, match="invalid_selection"):
        c.bind(include=["oc_c"])
    assert c.bind(include=["oc_a"])["selected"] == 1
    assert c.sync()["new"] == 2
    assert not any(p.get("container_id") == "oc_b" for _, p in api.calls)
    assert c.search(message_id="om_merge")[0]["forwarded_quotes"][0]["text"] == "hello"
    c.bind(all_chats=True)
    assert c.sync()["new"] == 2
    assert c.sync(full=True)["new"] == 0
    assert c.status()["available"] == 4
    assert len(c.search(mine=True)) == 3
    assert c.search(sender="Peer")[0]["id"] == "om_b"
    assert c.search(message_id="reply")[0]["parent"] == "om_b"
    assert c.search(end="2020-01-01") == []
    api.deleted = True
    c.sync()
    assert c.search(chat="oc_a") == []
    api.deleted = False
    c.sync()
    assert c.search(chat="oc_a") == []
    with closing(sqlite3.connect(c.db)) as db:
        assert db.execute("SELECT count(*) FROM quotes").fetchone() == (0,)
        assert db.execute(
            "SELECT count(*) FROM messages WHERE deleted AND text!=''"
        ).fetchone() == (0,)
    c.bind(all_chats=True, exclude=["oc_b"])
    assert c.search() == []
    c.sync()
    assert [r["id"] for r in c.chats()] == ["oc_a"]


@pytest.mark.parametrize("full", [False, True], ids=["incremental", "full"])
def test_sender_reconciliation(tmp_path, full):
    class Replay(Fake):
        def get(self, path, **params):
            if path == "messages":
                self.request = params
                return {"items": [self.message]}
            return super().get(path, **params)

    api = Replay()
    c = FeishuConnector(tmp_path, api)
    c.bind(include=["oc_a"])
    created = (int(time.time()) - 60) * 1000

    def sync(version, **fields):
        api.message = {
            "message_id": "om_a",
            "chat_id": "oc_a",
            "msg_type": "text",
            "create_time": str(created),
            "update_time": str(created + version * 1000),
            "body": {"content": json.dumps({"text": f"edit {version}"})},
            **fields,
        }
        result = c.sync(full=full)
        assert not result["errors"] and result["seen"] == result["total"] == 1
        row = c.search(message_id="om_a")[0]
        return row["sender_id"], row["mine"], row["text"]

    assert sync(0) == ("unknown", False, "edit 0")
    assert sync(1, sender={"id": api.user}) == (api.user, True, "edit 1")
    assert ("start_time" in api.request) == (not full)
    assert sync(2) == (api.user, True, "edit 2")
    assert sync(3, sender=None) == (api.user, True, "edit 3")
    assert sync(3, sender={"id": "ou_other"}) == ("ou_other", False, "edit 3")
    assert sync(4, sender={"id": ""}) == ("ou_other", False, "edit 4")
    assert sync(1, sender={"id": api.user}) == ("ou_other", False, "edit 4")
    assert sync(5, sender={"id": " ou_self "}) == (api.user, True, "edit 5")
    assert sync(6, sender={"id": "unknown"}) == (api.user, True, "edit 6")
    assert sync(7, sender={"id": 123}) == (api.user, True, "edit 7")


def test_failure_identity_pause_and_lock(tmp_path):
    api = Fake()
    c = FeishuConnector(tmp_path, api)
    c.bind(include=["oc_a"])
    api.fail = True
    assert c.sync()["errors"] == ["messages:network"]
    assert not c.chats()[0]["synced"]
    api.fail = False
    assert not c.sync()["errors"]
    api.user = "other"
    with pytest.raises(Problem, match="wrong_profile"):
        c.sync()
    with pytest.raises(Problem, match="wrong_profile"):
        c.bind(all_chats=True)
    with c.locked(), pytest.raises(Problem, match="sync_busy"):
        c.sync()
    (tmp_path / "paused").touch()
    assert c.sync()["paused"]


def test_bad_page():
    with pytest.raises(Problem, match="pagination"):
        list(
            pages(
                lambda *a, **k: {"items": [], "has_more": True, "page_token": "same"},
                "chats",
            )
        )


def test_direct_transport_without_cli(tmp_path):
    api = Fake()

    def respond(req, timeout):
        from urllib.parse import parse_qsl, urlsplit

        assert (
            req.get_method() == "GET"
            and req.get_header("Authorization") == "Bearer dummy"
        )
        parts = urlsplit(req.full_url)
        assert parts.netloc == "open.feishu.cn"
        if parts.path == "/open-apis/authen/v1/user_info":
            data = {"open_id": "ou_self", "name": "Me"}
        else:
            data = api.get(
                parts.path.removeprefix("/open-apis/im/v1/"),
                **dict(parse_qsl(parts.query)),
            )
        return io.BytesIO(json.dumps({"code": 0, "data": data}).encode())

    transport = UserTokenHTTP("cli_demo", lambda: "dummy")
    transport._open = respond
    c = FeishuConnector(tmp_path, transport)
    c.bind(all_chats=True)
    assert c.sync()["total"] == 4
    assert "dummy" not in (tmp_path / "settings.json").read_text()
    with pytest.raises(Problem, match="unsupported_route"):
        route("../unexpected")


def test_source_protocol(tmp_path):
    from jarvis_connectors.core import Store
    from jarvis_connectors.feishu_source import FeishuSource

    api = Fake()
    connector = FeishuConnector(tmp_path / "private", api)
    connector.bind(all_chats=True)
    connector.sync()
    source = FeishuSource(connector)
    db = Store(tmp_path / "test_store")
    assert db.sync("feishu:test", source, limit=4)["records"] == 4
    api.deleted = True
    connector.sync()
    assert db.sync("feishu:test", source, limit=4)["records"] == 2
    assert {r["id"] for r in db.search("feishu:test")} == {"reply", "om_b"}
