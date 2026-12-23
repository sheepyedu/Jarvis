import json
import plistlib
import sqlite3
from contextlib import closing

import pytest

from jarvis_connectors.messages import MessagesConnector, Problem
from jarvis_connectors.messages.engine import (
    attributed,
    card,
    readonly,
    sensitive,
    stamp,
)
from jarvis_connectors.messages_source import MessagesSource


def rich(s):
    data = s.encode()
    length = (
        bytes([len(data)])
        if len(data) < 128
        else b"\x81" + len(data).to_bytes(2, "little")
    )
    return (
        b"\x04\x0bstreamtypedNSAttributedStringNSString\x01\x2b"
        + length
        + data
        + b"\x86private metadata"
    )


def payload(s):
    return plistlib.dumps(
        {
            "$top": {"root": plistlib.UID(1)},
            "$objects": [
                "$null",
                {"NS.keys": [plistlib.UID(2)], "NS.objects": [plistlib.UID(3)]},
                "AccessibilityLabel",
                s,
            ],
        },
        fmt=plistlib.FMT_BINARY,
    )


@pytest.fixture
def sample(tmp_path):
    p = tmp_path / "chat.db"
    with closing(sqlite3.connect(p)) as db, db:
        db.executescript("""
        CREATE TABLE message(guid,text,date,is_from_me,service,handle_id,attributedBody,date_retracted DEFAULT 0,
        is_spam DEFAULT 0,is_sent DEFAULT 1,is_finished DEFAULT 1,is_system_message DEFAULT 0,schedule_state DEFAULT 0,
        date_edited DEFAULT 0,cache_has_attachments DEFAULT 0,payload_data,reply_to_guid);
        CREATE TABLE handle(id);
        CREATE TABLE chat(guid,display_name,chat_identifier,is_blackholed DEFAULT 0,style DEFAULT 45);
        CREATE TABLE chat_message_join(message_id,chat_id);
        CREATE TABLE chat_recoverable_message_join(message_id);
        INSERT INTO handle VALUES('+15550100123');
        INSERT INTO chat(guid,display_name,chat_identifier) VALUES('chat1','Team','chat'),('chat2','','+15550100123');
        """)
        for idx, txt in enumerate(
            [
                "hello",
                None,
                None,
                "验证码 123456",
                "trash",
                "spam",
                "draft",
                "retracted",
                "system",
                "scheduled",
                "not sent",
            ],
            1,
        ):
            db.execute(
                "insert into message(guid,text,date,is_from_me,service,handle_id) values(?,?,800000000000000000,?,?,1)",
                (
                    "guid" + str(idx),
                    txt,
                    int(idx in (2, 11)),
                    ["SMS", "RCS", "iMessage"][(idx - 1) % 3],
                ),
            )
            db.execute(
                "insert into chat_message_join values(?,?)", (idx, 1 if idx < 3 else 2)
            )
        db.execute(
            'update message set attributedBody=?,reply_to_guid="guid1" where rowid=2',
            (rich("今天天气好"),),
        )
        db.execute(
            "update message set payload_data=?,cache_has_attachments=1 where rowid=3",
            (payload("Apple 测试卡片"),),
        )
        db.executescript("""
        insert into chat_recoverable_message_join values(5);
        update message set is_spam=1 where rowid=6;
        update message set is_finished=0 where rowid=7;
        update message set date_retracted=1 where rowid=8;
        update message set is_system_message=1 where rowid=9;
        update message set schedule_state=1 where rowid=10;
        update message set is_sent=0 where rowid=11;
        """)
    return MessagesConnector(tmp_path / "cache", p)


def test_readonly_and_filters(sample):
    original = sample.source.read_bytes()
    with readonly(sample.source) as db, pytest.raises(sqlite3.OperationalError):
        db.execute("DELETE FROM message")
    assert sum(sample.probe()["services"].values()) == 4
    assert not sample.db.exists()
    assert sample.bind(all_chats=True)["selected"] == 2
    result = sample.sync()
    assert result["filtered"] == 1 and result["changed_or_new"] == 3
    assert not sample.sync()["changed_or_new"]
    assert sample.source.read_bytes() == original
    assert sample.status()["mine"] == 1
    assert sample.search(mine=True)[0]["body"] == "今天天气好"
    assert sample.search(keyword="测试卡片")[0]["kind"] == "card"
    assert (
        sample.search(mine=True)[0]["parent"] == sample.search(keyword="hello")[0]["id"]
    )
    assert sample.search(end="2010-01-01") == []
    assert sample.search(service="sms")[0]["actor"] == "***123"
    assert all(
        b"123456" not in f.read_bytes() and b"+15550100123" not in f.read_bytes()
        for f in sample.home.iterdir()
    )
    first = sample.search(limit=1)
    assert first + sample.search(cursor=first[0]["cursor"]) == sample.search()
    assert len(list(MessagesSource(sample).items(20, {}))) == 3


def test_selection_and_deletion(sample):
    with pytest.raises(Problem, match="choose_all_or_list"):
        sample.bind()
    with pytest.raises(Problem, match="invalid_selection"):
        sample.bind(include=["unknown"])
    sample.bind(all_chats=True)
    sample.sync()
    selection = next(x["chat_id"] for x in sample.discover() if x["chat"] == "Team")
    sample.bind(include=[selection])
    assert len(sample.search()) == 2
    with closing(sqlite3.connect(sample.source)) as db, db:
        db.execute(
            "update message set text='edited',date_edited=810000000000000000 where rowid=1"
        )
        db.execute("update message set date_retracted=1 where rowid=2")
    result = sample.sync()
    assert result["removed"] == 1 and result["changed_or_new"] == 1
    assert sample.search()[0]["body"] == "edited"
    with closing(sqlite3.connect(sample.source)) as db, db:
        db.execute("delete from chat_message_join")
    assert sample.sync()["removed"] == 1 and not sample.search()


def test_failure_retains_snapshot(sample):
    with pytest.raises(Problem, match="not_bound"):
        sample.sync()
    sample.bind(all_chats=True)
    sample.sync()
    old = sample.search()
    sample.paused.touch()
    assert sample.sync()["paused"]
    sample.paused.unlink()
    with sample.locked(), pytest.raises(Problem, match="sync_busy"):
        sample.sync()
    with closing(sqlite3.connect(sample.source)) as db, db:
        db.execute("DROP TABLE handle")
    with pytest.raises(Problem, match="unsupported_schema"):
        sample.sync()
    assert sample.search() == old
    sample.source.rename(sample.source.with_suffix(".old"))
    sample.source.touch()
    with pytest.raises(Problem, match="source_changed"):
        sample.sync()
    assert sample.status()["error"] == "source_changed"


def test_formats_and_bounds():
    for s in ["中文🙂", "x" * 2000]:
        assert attributed(rich(s)) == s
        assert attributed(rich(s)[:-18]) == ""
    assert not attributed(b"random")
    assert not card(b"bplist00broken")
    assert stamp(800000000) == stamp(800000000000) == stamp(800000000000000000)
    for text in [
        "OＴP: １２３４５６",
        "验 证 码 12 34",
        "取件码 10-123",
        "Your security code: 1234",
        "123456 is your login code",
        "token=abc",
        "付款口令",
    ]:
        from jarvis_connectors.messages.engine import norm

        assert sensitive(norm(text))


def test_cli_boundary(sample, monkeypatch, capsys):
    import sys

    from jarvis_connectors import cli
    from jarvis_connectors.messages import __main__ as entry

    sample.bind(all_chats=True)
    sample.sync()
    monkeypatch.setattr(entry, "MessagesConnector", lambda: sample)
    monkeypatch.setattr(
        sys, "argv", ["jarvis-connect", "messages", "search", "--received"]
    )
    assert cli.main() == 0
    assert len(json.loads(capsys.readouterr().out)) == 2
    monkeypatch.setattr(sys, "argv", ["jarvis-connect", "describe"])
    cli.main()
    assert "messages" in json.loads(capsys.readouterr().out)["sources"]
