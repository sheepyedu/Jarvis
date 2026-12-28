"""End-to-end plaintext import tests using invented conversations."""

import json
import sqlite3
import subprocess
import sys
from pathlib import Path

import pytest

ADAPTER = (
    Path(__file__).resolve().parents[2] / "macOS/Resources/OddotID/connector_sources.py"
)
SCOPE = {"mode": "all", "direct": True, "group": True, "peers": []}


def call(file, **options):
    request = dict(
        kind="wechat-export", scope=str(file), root=str(file.parent), **options
    )
    result = subprocess.run(
        [sys.executable, "-I", "-B", "-S", ADAPTER],
        input=json.dumps(request).encode(),
        capture_output=True,
        check=True,
    )
    return json.loads(result.stdout)


def contents(file):
    with sqlite3.connect(file.parent / "wechat-export/snapshot.sqlite3") as db:
        return [row[0] for row in db.execute("SELECT body FROM events ORDER BY ts")]


def test_list_and_filter_export_then_replace_cache(tmp_path):
    file = tmp_path / "bridge.jsonl"
    rows = [
        {"chat_id": "wxid_a", "text": "one"},
        {"chat_id": "wxid_b", "text": "two"},
        {"chat_id": "r@chatroom", "sender": "wxid_a", "text": "room"},
        {"text": "no id"},
    ]
    file.write_text(
        "\n".join(
            json.dumps(dict(id="1", chat="same", timestamp=1797800000 + i, **r))
            for i, r in enumerate(rows)
        )
    )
    metadata = call(file, action="list_chats")
    assert metadata["chats"] == [
        {"id": "id:wxid_a", "name": "same", "kind": "direct"},
        {"id": "id:wxid_b", "name": "same", "kind": "direct"},
        {"id": "id:r@chatroom", "name": "same", "kind": "group"},
        {"id": "name:same", "name": "same", "kind": "unknown"},
    ]
    assert not (tmp_path / "wechat-export").exists()
    assert call(file)["count"] == 4
    allow = {**SCOPE, "mode": "allow", "peers": ["id:wxid_a", "id:r@chatroom"]}
    assert call(file, wechatScope=allow)["count"] == 2
    assert contents(file) == ["one", "room"]
    assert call(file, wechatScope={**allow, "mode": "deny"})["count"] == 2
    assert contents(file) == ["two", "no id"]
    assert call(file, wechatScope={**SCOPE, "group": False})["count"] == 2
    assert contents(file) == ["one", "two"]
    assert call(file, wechatScope={**allow, "direct": False})["count"] == 1
    assert contents(file) == ["room"]
    for invalid in (None, {}, {**allow, "direct": "false"}, {**allow, "mode": "oops"}):
        assert call(file, wechatScope=invalid) == {"error": "wechat_scope"}
        assert contents(file) == ["room"]
    assert call(file, wechatScope={**allow, "peers": []})["count"] == 0
    assert not contents(file)
    assert call(file, wechatScope=allow)["count"] == 2
    file.write_text("")
    assert call(file, wechatScope=allow) == {"error": "empty"}
    assert contents(file) == ["one", "room"]


def test_legacy_csv_titles_and_typed_rows(tmp_path):
    file = tmp_path / "legacy.csv"
    file.write_text(
        "chat,timestamp,text,chat_type\n"
        "Sample,1750000000,a,\nSample,1750000001,b,\n"
        "Design,1750000002,c,group\nDan,1750000003,d,direct\n"
    )
    assert (
        call(file, wechatScope={**SCOPE, "mode": "allow", "peers": ["name:Sample"]})[
            "count"
        ]
        == 2
    )
    assert contents(file) == ["a", "b"]
    assert call(file, wechatScope={**SCOPE, "direct": False})["count"] == 1
    assert contents(file) == ["c"]


@pytest.mark.parametrize("suffix", [".json", ".jsonl"])
def test_chatlab_group_id_not_sender(tmp_path, suffix):
    file = tmp_path / ("log" + suffix)
    header = {
        "chatlab": {"version": "0.0.2"},
        "meta": {"name": "Lab", "ownerId": "myself", "groupId": "g1"},
    }
    msg = {"timestamp": 1797800000, "content": "sample", "sender": "wxid_a"}
    if suffix == ".json":
        file.write_text(json.dumps({**header, "messages": [msg]}))
    else:
        file.write_text(
            json.dumps(dict(_type="header", **header)) + "\n" + json.dumps(msg)
        )
    assert call(file, action="list_chats")["chats"] == [
        {"id": "id:g1", "name": "Lab", "kind": "group"}
    ]
    assert call(file, wechatScope={**SCOPE, "direct": False})["count"] == 1
    assert call(file, wechatScope={**SCOPE, "group": False})["count"] == 0
