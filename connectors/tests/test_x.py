import io
import json
import struct
import sys
import zipfile

import pytest

from jarvis_connectors.x import Problem, XConnector, native
from jarvis_connectors.x_source import XSource


def record(kind="post", author="alice", key="123"):
    return {
        "id": key,
        "kind": kind,
        "author": author,
        "text": "notes",
        "published": "2026-12-12T13:45:00.000Z",
    }


def test_isolation_and_projection(tmp_path):
    c = XConnector(tmp_path)
    c.bind("@Alice", ["post", "bookmark"])
    with pytest.raises(Problem, match="account_changed"):
        c.accept("bob", "post", [record()])
    with pytest.raises(Problem, match="wrong_author"):
        c.accept("alice", "post", [record(author="bob")])
    with pytest.raises(Problem, match="scope_denied"):
        c.accept("alice", "history", [])
    with pytest.raises(Problem):
        c.accept("alice", "post", [record("bookmark")])
    assert not c.db.exists()
    assert c.accept("alice", "post", [record(), record()])["new"] == 1
    assert not c.accept("ALICE", "post", [record()])["new"]
    assert c.accept("alice", "bookmark", [record("bookmark", "bob")])["new"] == 1
    assert c.status()["available"] == 2
    assert c.search(mine=True)[0]["author"] == "alice"
    assert len(c.search(mine=True)) == 1
    assert c.search()[1:] == c.search(cursor=c.search()[0]["cursor"])
    assert len(list(XSource(c).items(10, {}))) == 2
    c.bind("alice", ["post"])
    assert len(c.search()) == 1
    c.paused.touch()
    with pytest.raises(Problem, match="paused"):
        c.accept("alice", "post", [record()])


def test_archive(tmp_path):
    c = XConnector(tmp_path / "store")
    c.bind("alice", ["post", "reply", "like", "bookmark"])
    f = tmp_path / "export.zip"
    with zipfile.ZipFile(f, "w") as z:
        z.writestr(
            "data/account.js",
            'window.YTD.account.part0 = [{"account":{"username":"Alice","accountId":"123"}}]',
        )
        z.writestr(
            "data/tweets.js",
            "window.YTD.tweets.part0 = "
            + json.dumps(
                [
                    {
                        "tweet": {
                            "id_str": "123",
                            "created_at": "Sat Dec 12 13:45:00 +0000 2026",
                            "full_text": "notes expanded",
                        }
                    },
                    {
                        "tweet": {
                            "id_str": "6",
                            "full_text": "Reply",
                            "in_reply_to_status_id_str": "2",
                        }
                    },
                    {"tweet": {"id_str": "7", "full_text": "RT @other: ignore"}},
                ]
            ),
        )
        z.writestr(
            "data/like.js",
            'window.YTD.like.part0 = [{"like":{"tweetId":"99","fullText":"test"}}]',
        )
        z.writestr("data/direct-messages.js", "private ignored file")
        z.writestr("../junk", "unsafe")
    assert c.import_archive(f) == {"files": 2, "new": 3, "observed": 3, "skipped": 1}
    assert c.import_archive(f)["new"] == 0
    assert not c.status()["last_browser_batch"]
    c.accept("alice", "post", [record()])
    assert c.search(kind="post")[0]["body"] == "notes expanded"
    assert c.search(kind="post")[0]["published_at"].startswith("2026-12-12T21:45")
    assert len(c.search(mine=True)) == 2
    assert b"private ignored file" not in c.db.read_bytes()
    assert not (tmp_path / "junk").exists()
    with pytest.raises(Problem):
        c.verify_archive_id("999")


def test_archive_denies_code(tmp_path):
    c = XConnector(tmp_path / "store")
    c.bind("alice", ["post"])
    (tmp_path / "account.js").write_text(
        "window.YTD.account.part0 = [];throw new Error()"
    )
    with pytest.raises(ValueError):
        c.import_archive(tmp_path)
    assert not c.db.exists()


def test_framed_receiver(tmp_path, monkeypatch):
    c = XConnector(tmp_path)
    c.bind("alice", ["post"])
    monkeypatch.setattr(native, "Engine", lambda: c)
    monkeypatch.setattr(sys, "argv", ["host", "chrome-extension://unrelated/"])
    assert native.main() == 1
    monkeypatch.setattr(sys, "argv", ["host", native.origin()])
    msg = {
        "op": "observe",
        "account": "alice",
        "category": "post",
        "entries": [dict(record(), text="token=HIDE")],
    }
    output = io.BytesIO()
    monkeypatch.setattr(sys, "stdin", io.TextIOWrapper(io.BytesIO(native.frame(msg))))
    monkeypatch.setattr(sys, "stdout", io.TextIOWrapper(output))
    assert native.main() == 0
    raw = output.getvalue()
    assert struct.unpack("=I", raw[:4])[0] == len(raw) - 4
    assert json.loads(raw[4:])["new"] == 1
    assert b"HIDE" not in raw and b"HIDE" not in c.db.read_bytes()
    assert c.status()["last_browser_batch"]["count"] == 1


def test_manifest_permissions():
    config = json.loads((native.EXT / "manifest.json").read_text())
    assert config["permissions"] == ["nativeMessaging"]
    assert config["content_scripts"][0]["matches"] == ["https://x.com/*"]
    assert not config.get("externally_connectable")


def test_visible_claims(tmp_path):
    from jarvis_connectors.x.visible import import_visible

    c = XConnector(tmp_path)
    c.bind("alice", ["bookmark", "reply"])
    r = {
        "account": "alice",
        "kind": "bookmark",
        "url": "https://x.com/bob/status/1337",
        "text": "label",
    }
    assert import_visible(c, r)["new"] == 1
    assert not c.status()["last_browser_batch"]
    assert c.search()[0]["source"] == "manual"
    assert (
        c.accept("alice", "bookmark", [record("bookmark", "bob", "1337")])["new"] == 0
    )
    assert c.status()["last_browser_batch"]["category"] == "bookmark"
    assert c.search()[0]["published"]
    with pytest.raises(Problem):
        import_visible(c, {**r, "kind": "reply"})
    with pytest.raises(Problem):
        import_visible(c, {**r, "url": "https://wrong.host/bob/status/1337"})


def test_desktop_archive_binding_rollback(tmp_path):
    """An error in the final dataset cannot publish earlier batches or replace scope."""
    c = XConnector(tmp_path / "cache")
    path = tmp_path / "download.zip"

    def archive(user="alice", uid="123", *, corrupt=False):
        with zipfile.ZipFile(path, "w") as z:
            z.writestr("folder/data/account.js", json.dumps(
                [{"account": {"username": user, "accountId": uid}}]
            ))
            z.writestr("folder/data/like.js", '[{"like":{"tweetId":"22"}}]')
            z.writestr("folder/data/tweets.js", "invalid" if corrupt else
                       '[{"tweet":{"id_str":"21","full_text":"fixture"}}]')

    archive()
    assert c.bind_archive("@alice", ["post"], path)["new"] == 1
    before = c.cfg.read_bytes()
    assert c.status()["archive_count"] == 1 and not c.delivery()
    for kwargs, expected in [
        ({"user": "other"}, "account_changed"),
        ({"uid": "999"}, "account_changed"),
        ({"corrupt": True}, "archive_format"),
    ]:
        archive(**kwargs)
        with pytest.raises(Problem, match=expected):
            c.bind_archive("alice", ["like", "post"], path)
        assert c.cfg.read_bytes() == before
        with c.read() as db:
            assert db.execute("SELECT COUNT(*) FROM events").fetchone()[0] == 1
    archive()
    with pytest.raises(Problem, match="archive_no_category"):
        c.bind_archive("alice", ["bookmark"], path)
    assert c.cfg.read_bytes() == before
    assert c.bind_archive("alice", ["like", "post"], path)["new"] == 1
