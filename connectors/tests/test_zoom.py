import pytest

from jarvis_connectors.core import Store
from jarvis_connectors.zoom import Local, Zoom, clean, oauth


def test_pkce_and_redirect():
    assert (
        oauth.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
    )
    assert oauth.callback("/zoom/callback?code=one&state=xyz", "xyz") == "one"
    assert oauth.callback("/other?code=one&state=xyz", "xyz") is None
    assert oauth.callback("/zoom/callback?code=one&state=abc", "xyz") is None


def test_reject_excess_scope(monkeypatch):
    class Response:
        status_code = 200

        def json(self):
            return {"scope": oauth.MEETINGS + " meeting:write:meeting"}

    monkeypatch.setattr(oauth.requests, "post", lambda *a, **kw: Response())
    with pytest.raises(RuntimeError, match="scope_mismatch"):
        oauth.exchange("test", {})


def test_refresh(monkeypatch, tmp_path):
    monkeypatch.setattr(oauth, "ROOT", tmp_path)
    old = {"expires": 0, "client": "public", "refresh": "one"}
    monkeypatch.setattr(oauth.auth, "load", lambda *args: old)
    monkeypatch.setattr(oauth.auth, "save", lambda k, p, data: old.update(data))

    def exchange(client, fields):
        assert fields["refresh_token"] == "one"
        return {"refresh": "two", "expires": 10**11}

    monkeypatch.setattr(oauth, "exchange", exchange)
    assert oauth.get_credentials("test")["refresh"] == "two"
    assert oauth.get_credentials("test")["refresh"] == "two"


def mock_source(chat=True):
    obj = Zoom({"access": "test", "scopes": list(oauth.CHAT)}, chat=chat)

    def call(path, params=None):
        if path == "/users/me":
            return {"id": "self", "email": "self@example.org"}
        if path == "/users/me/meetings":
            if params["type"] == "previous_meetings":
                return {"meetings": []}
            second = "next_page_token" in params
            return {
                "meetings": [
                    {
                        "id": 123456789,
                        "topic": "sync https://zoom.us/j/123456789?pwd=redact",
                        "start_time": f"2026-12-{15 + int(second)}T12:00:00Z",
                    }
                ],
                "next_page_token": "" if second else "next",
            }
        if path == "/chat/users/me/sessions":
            return {
                "sessions": [
                    {"type": "1:1", "peer_contact_user_id": "x"},
                    {"type": "groupchat", "channel_id": "y"},
                ]
            }
        if path == "/chat/users/me/messages":
            assert params.get("to_contact") == "x" or params.get("to_channel") == "y"
            return {
                "messages": [
                    {
                        "id": "1",
                        "sender": "self@example.org",
                        "date_time": "2026-12-17T00:00:01Z",
                        "message": "OK 密码: 2358",
                    },
                    {"id": "2", "status": "Deleted", "message": "invisible"},
                ]
            }
        raise AssertionError(path)

    obj.request = call
    return obj


def test_cloud(tmp_path):
    db = Store(tmp_path)
    for _ in range(2):
        result = db.sync("zoom:t", mock_source(), 20)
        assert result["records"] == 4
    rows = list(db.search())
    assert sum(r["meta"].get("mine") is True for r in rows) == 2
    assert not any(
        x in repr(rows) for x in ("redact", "invisible", "2358", "123456789")
    )
    assert len(list(mock_source(False).items(10, {}))) == 2


def test_page_failure():
    source = mock_source()
    source.request = lambda *a, **kw: {"meetings": [], "next_page_token": "same"}
    with pytest.raises(RuntimeError, match="invalid_cursor"):
        list(source.items(100, {}))


def test_local(tmp_path):
    root = tmp_path / "Zoom"
    root.mkdir()
    for file in (
        "meeting_saved_chat.txt",
        "transcript.vtt",
        "captions.srt",
        "record.mp4",
        "unrelated.txt",
    ):
        (root / file).write_text("hello 1234567890")
    (root / "linked.vtt").symlink_to(root / "unrelated.txt")
    obj = Local(root)
    rows = list(obj.items(100, {}))
    assert len(rows) == 4 and sum(bool(i.body) for i in rows) == 3
    assert "1234567890" not in repr(rows)
    assert all(not i.meta["attendance_verified"] for i in rows)
    assert clean("meeting: 123 456 7890") == "meeting: [号码]"


def test_no_chat_scope():
    src = mock_source()
    src.scopes = set()
    with pytest.raises(RuntimeError, match="zoom_chat_scope"):
        list(src.items(50, {}))


def test_scope_success(monkeypatch):
    permissions = {oauth.MEETINGS, "user:read:user", *oauth.CHAT}

    class Response:
        status_code = 200

        def json(self):
            return {
                "scope": " ".join(permissions),
                "expires_in": 3600,
                "access_token": "temp",
                "refresh_token": "next",
            }

    def post(url, **kwargs):
        assert url == oauth.TOKEN
        assert not kwargs["allow_redirects"] and "client_secret" not in kwargs["data"]
        assert kwargs["data"]["client_id"] == "public"
        return Response()

    monkeypatch.setattr(oauth.requests, "post", post)
    assert oauth.exchange("public", {})["scopes"] == sorted(permissions)


def test_empty_realistic_snapshot(tmp_path):
    obj = mock_source()

    def empty(path, params=None):
        if path == "/users/me":
            return {"id": "me"}
        return {path.rsplit("/", 1)[1]: []}

    obj.request = empty
    db = Store(tmp_path)
    assert db.sync("zoom:empty", obj, options={"counts": obj.counts})["records"] == 0
    assert db.options("zoom:empty")["counts"] == dict.fromkeys(
        ("upcoming_meetings", "previous_meetings", "sessions", "messages"), 0
    )
    assert db.status()[0]["last_ok"]


@pytest.fixture
def usage_cache(tmp_path, monkeypatch):
    from jarvis_connectors import core, mac, zoom
    from jarvis_connectors.zoom import __main__ as commands

    root = tmp_path / "Zoom"
    root.mkdir()
    db = Store(tmp_path / "cache")
    monkeypatch.setattr(commands, "Store", lambda: db)
    monkeypatch.setattr(zoom, "bounds", lambda kind: (1000, 2000))
    monkeypatch.setattr(
        mac.UsageSource,
        "open",
        lambda *_: pytest.fail("must only read Jarvis snapshots"),
    )

    def fill(start=950, end=1500, exclude=None, rows=()):
        class Source:
            def identity(self):
                return "test usage"

            def items(self, limit, previous):
                for i, (app, a, b) in enumerate(rows):
                    yield core.Item(
                        str(i),
                        core.utc(a),
                        app,
                        "",
                        meta={"bundle_id": app, "start": a, "end": b, "seconds": b - a},
                    )

        db.sync(
            "usage:default",
            Source(),
            full=True,
            options={
                "start": mac.local(start),
                "end": mac.local(end),
                "exclude": exclude or [],
            },
        )

    return db, root, fill


def test_usage_snapshot_range_and_cli(usage_cache):
    from jarvis_connectors.mac import local
    from jarvis_connectors.zoom.__main__ import parser, run

    db, root, fill = usage_cache
    fill(
        rows=[
            ("us.zoom.xos", 950, 970),
            ("us.zoom.xos", 980, 1120),
            ("us.zoom.xos.helper", 1050, 1180),
            ("us.zoom.xos", 1440, 1600),
            ("us.zoom.xos", 1510, 1520),
        ]
    )
    args = ["--local", "--folder", str(root), "--usage"]
    probed = run(parser().parse_args(["probe", *args]))
    assert probed["counts"] == {"app_usage": 2}
    assert probed["usage_snapshot"] == {
        "as_of": db.status()[0]["last_ok"],
        "start": local(1000),
        "end": local(1500),
    }
    assert not db.options("zoom-local:default")
    synced = run(parser().parse_args(["sync", *args]))
    assert (
        db.options("zoom-local:default")["usage_snapshot"] == synced["usage_snapshot"]
    )
    rows = list(db.search("zoom-local:default"))
    assert [
        (r["meta"]["start"], r["meta"]["end"], r["meta"]["seconds"]) for r in rows
    ] == [(1440, 1500, 60), (1000, 1120, 120)]
    assert all(not r["meta"]["attendance_verified"] for r in rows)


def test_usage_missing_stale_excluded_and_failed_preserve_previous(usage_cache):
    db, root, fill = usage_cache
    source = Local(root, usage=True, store=db)
    with pytest.raises(RuntimeError, match="zoom_usage_unavailable"):
        list(source.items(20, {}))
    assert not list(Local(root, store=db).items(20, {}))
    fill()
    assert not list(source.items(20, {}))
    assert source.counts == {"app_usage": 0}
    fill(rows=[("us.zoom.xos", 1050, 1110)])
    name = "zoom-local:default"
    db.sync(name, source, full=True)
    previous = list(db.search(name))
    assert len(previous) == 1
    fill(end=1000)
    with pytest.raises(RuntimeError, match="zoom_usage_stale"):
        db.sync(name, source, full=True)
    fill(exclude=["us.zoom.xos"])
    with pytest.raises(RuntimeError, match="zoom_usage_excluded"):
        db.sync(name, source, full=True)
    fill()
    with db.open() as conn:
        conn.execute(
            "UPDATE state SET last_error='failed' WHERE source='usage:default'"
        )
    with pytest.raises(RuntimeError, match="zoom_usage_unavailable"):
        db.sync(name, source, full=True)
    assert list(db.search(name)) == previous
