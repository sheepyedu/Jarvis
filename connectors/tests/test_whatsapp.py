import json
import sqlite3
import zipfile
from contextlib import closing
from types import SimpleNamespace

import pytest

from jarvis_connectors import cli
from jarvis_connectors.whatsapp import Problem, WhatsAppConnector, service
from jarvis_connectors.whatsapp_source import WhatsAppSource


@pytest.fixture
def client(tmp_path):
    c = WhatsAppConnector(tmp_path / "cache", tmp_path / "chat.sqlite")
    with closing(sqlite3.connect(c.source)) as db:
        db.executescript("""
        CREATE TABLE Z_METADATA(Z_UUID);
        INSERT INTO Z_METADATA VALUES('store-one');
        CREATE TABLE ZWACHATSESSION(Z_PK INTEGER PRIMARY KEY,ZCONTACTJID,ZPARTNERNAME,ZHIDDEN,ZREMOVED,ZARCHIVED);
        INSERT INTO ZWACHATSESSION VALUES(1,'11@lid','Alex',0,0,0),(2,'22@g.us','Team',0,0,0),
          (3,'33@lid','Hidden',1,0,0),(4,'44@lid','Removed',0,1,0),(5,'55@lid','Archive',0,0,1),
          (6,'status@broadcast','Status',0,0,0);
        CREATE TABLE ZWAGROUPMEMBER(Z_PK,ZCHATSESSION,ZMEMBERJID,ZCONTACTNAME);
        INSERT INTO ZWAGROUPMEMBER VALUES(7,2,'77@s.whatsapp.net','Dana');
        CREATE TABLE ZWAMESSAGE(ZCHATSESSION,ZISFROMME,ZTEXT,ZSTANZAID,ZMESSAGEDATE DEFAULT 819369023.095,
         ZMESSAGETYPE DEFAULT 0,ZGROUPEVENTTYPE DEFAULT 0,ZMESSAGEERRORSTATUS DEFAULT 0,ZGROUPMEMBER,ZFROMJID,ZPUSHNAME);
        INSERT INTO ZWAMESSAGE(ZCHATSESSION,ZISFROMME,ZTEXT,ZSTANZAID,ZGROUPMEMBER)
         VALUES(1,1,'my note','a',NULL),(1,0,'hello','b',NULL),(2,0,'group','a',7),
          (1,0,'验证码 123456','c',NULL),(1,0,'','d',NULL),(2,0,'unknown','e',NULL);
        INSERT INTO ZWAMESSAGE(ZCHATSESSION,ZISFROMME,ZTEXT,ZSTANZAID,ZMESSAGETYPE,ZGROUPEVENTTYPE,ZMESSAGEERRORSTATUS)
         VALUES(1,0,'system','f',10,2,0),(1,1,'failed','g',0,0,1),(2,0,'media','h',1,0,0);
        INSERT INTO ZWAMESSAGE(ZCHATSESSION,ZISFROMME,ZTEXT,ZSTANZAID)
         SELECT Z_PK,0,'skip','z' FROM ZWACHATSESSION WHERE Z_PK>2;
        """)
    return c


def change(client, sql):
    with closing(sqlite3.connect(client.source)) as db:
        db.executescript(sql)


def test_read_only_and_queries(client):
    before = client.source.read_bytes()
    assert client.probe()["visible_chats"] == 2
    assert client.bind(True)["selected"] == 2
    assert client.sync()["available"] == 4
    assert client.sync()["changed_or_new"] == 0
    assert client.source.read_bytes() == before
    assert len(client.search(mine=False)) == 3
    first = client.search(mine=True)[0]
    assert first["actor"] == "我" and first["time"] == "2026-12-19T18:30:23.095+08:00"
    assert client.search(message_id=first["id"]) == [first]
    assert client.search(sender="Dana")[0]["body"] == "group"
    assert client.search(keyword="unknown")[0]["actor_id"] is None
    assert len(client.search(cursor=client.search(limit=1)[0]["cursor"])) == 3
    assert not client.search(end="2026-12-19T18:30")
    assert len(client.search(start="2026-12-19T18:30")) == 4
    assert not any(
        x in json.dumps(client.search())
        for x in ["@lid", "@g.us", "123456", "skip", "failed", "media", "system"]
    )
    src = WhatsAppSource(client)
    assert src.identity().startswith("whatsapp:")
    assert (
        len({i.id for i in src.items(10, {}) if i.meta["service"] == "WhatsApp"}) == 4
    )
    assert client.db.stat().st_mode & 0o777 == 0o600


def test_scope_and_future(client):
    with pytest.raises(Problem, match="choose_all"):
        client.bind()
    with pytest.raises(Problem, match="invalid_selection"):
        client.bind(include=["bogus"])
    direct = next(c["chat_id"] for c in client.discover() if not c["group"])
    client.bind(True, exclude=[direct])
    client.sync()
    assert len(client.search()) == 2
    change(
        client,
        """INSERT INTO ZWACHATSESSION VALUES(9,'99@lid','New',0,0,0);
     INSERT INTO ZWAMESSAGE(ZCHATSESSION,ZISFROMME,ZTEXT,ZSTANZAID) VALUES(9,0,'future','next');""",
    )
    assert client.sync()["changed_or_new"] == 1
    assert len(client.search(keyword="future")) == 1
    client.bind(include=[direct])
    assert not client.search()
    assert client.sync()["available"] == 2


def test_edits_removal_and_pause(client):
    client.bind(True)
    client.sync()
    client.paused.touch()
    change(
        client,
        "UPDATE ZWAMESSAGE SET ZTEXT='changed' WHERE ZSTANZAID='b'; UPDATE ZWACHATSESSION SET ZHIDDEN=1 WHERE Z_PK=2;",
    )
    assert client.sync()["paused"]
    assert len(client.search()) == 4
    client.paused.unlink()
    r = client.sync()
    assert (r["removed"], r["changed_or_new"]) == (2, 1)
    assert client.search(keyword="changed")[0]["updated"] > 0
    change(client, "DELETE FROM ZWAMESSAGE")
    assert client.sync()["removed"] == 2


def test_binding_and_failure(client):
    with pytest.raises(Problem, match="not_bound"):
        client.sync()
    client.bind(True)
    client.background()
    assert json.loads((client.home / "background.json").read_text())["verified"]
    change(client, "UPDATE Z_METADATA SET Z_UUID='another'")
    assert client.probe()["matches_binding"] is False
    with pytest.raises(Problem, match="source_changed"):
        client.background()
    assert not json.loads((client.home / "background.json").read_text())["verified"]
    client.settings.unlink()
    with pytest.raises(Problem, match="source_changed"):
        client.bind(True)
    change(client, "DROP TABLE ZWAMESSAGE")
    with pytest.raises(Problem, match="unsupported_schema"):
        client.probe()
    assert len(client.search()) == 4


def test_missing_and_unreadable(tmp_path):
    c = WhatsAppConnector(tmp_path / "cache", tmp_path / "missing")
    with pytest.raises(Problem, match="whatsapp_unavailable"):
        c.probe()
    assert not c.source.exists()
    c.source.write_bytes(b"unrecognized store" * 100)
    with pytest.raises(Problem, match="unsupported_store"):
        c.probe()


def test_packaging_and_catalog(tmp_path):
    path = tmp_path / "reader.pyz"
    service.archive(path)
    with zipfile.ZipFile(path) as z:
        assert len(z.namelist()) == 5
        assert z.read("__main__.py").endswith(b"WhatsAppConnector().background()\n")
    wa = cli.run(SimpleNamespace(op="describe"))["sources"]["whatsapp"]
    assert wa["command"] == ["jarvis-connect", "whatsapp"]
    assert not wa["fields"][-1]["default"]
