"""Synthetic Feishu data only. No system credentials, network, or IM state."""

import base64
import io
import json
import sys
from datetime import datetime
from types import SimpleNamespace
from unittest.mock import MagicMock

import pytest

from jarvis_connectors import auth
from jarvis_connectors.feishu import materials as m
from jarvis_connectors.feishu import oauth
from jarvis_connectors.jarvis import onboarding


@pytest.fixture(autouse=True)
def isolate(monkeypatch, tmp_path):
    monkeypatch.setattr(onboarding, "ROOT", tmp_path)
    for obj, name in [
        (auth, "load"),
        (auth, "save"),
        (m.requests, "request"),
        (m.requests, "post"),
    ]:
        monkeypatch.setattr(
            obj, name, lambda *a, **k: pytest.fail("unexpected external call")
        )


@pytest.fixture
def api(monkeypatch):
    routes = {
        "/wiki/v2/spaces/get_node": {"node": {"obj_type": "docx", "obj_token": "D"}},
        "/docx/v1/documents/D": {
            "document": {"document_id": "D", "title": "Title", "revision_id": 1}
        },
        "/docx/v1/documents/D/raw_content": {"content": "Body"},
        "/vc/v1/meetings/123": {
            "meeting": {"id": "123", "topic": "Meeting", "note_id": "N"}
        },
        "/vc/v1/notes/N": {
            "note": {"artifacts": [{"artifact_type": 1, "doc_token": "D"}]}
        },
        "/vc/v1/meetings/123/recording": {
            "recording": {"url": "https://vc.feishu.cn/minutes/M"}
        },
        "/minutes/v1/minutes/M/artifacts": {"summary": "摘要"},
        "/drive/v1/permissions/D/members/auth": {"auth_result": True},
        "/drive/v1/permissions/M/members/auth": {"auth_result": True},
        m.EXPORT: {"ticket": "T"},
        m.EXPORT + "/T": {"result": {"job_status": 0, "file_token": "F"}},
        m.EXPORT + "/file/F/download": b"PK\x03\x04doc",
    }
    client = SimpleNamespace(
        account="a",
        name="Test",
        mode="oauth",
        user="ou_test",
        cli=None,
        call=MagicMock(side_effect=lambda path, **kwargs: routes[path]),
        routes=routes,
    )
    monkeypatch.setattr(m, "Session", lambda: client)
    return client


def call(action, **kwargs):
    return onboarding.handle(
        dict(source="feishu", operation="materials", action=action, **kwargs)
    )


def selected(kind="document", target="https://team.feishu.cn/wiki/W"):
    row = call("preview", kind=kind, target=target)
    return {
        "kind": kind,
        "target": target,
        "account": row["account"],
        "sourceID": row["sourceID"],
        "revision": row["revision"],
        "format": row["format"],
    }


def test_search(api):
    item = {
        "result_meta": {"url": "https://team.feishu.cn/wiki/W?a=b"},
        "title_highlighted": "<hb>Hello</hb>",
    }
    api.routes["/search/v2/doc_wiki/search"] = {
        "res_units": [item, item, {"result_meta": {"url": "https://evil.test/docx/x"}}],
        "has_more": True,
        "page_token": "p",
    }
    result = call("documents", query="Hello")
    assert result["cursor"] == "p"
    assert result["rows"] == [
        {"title": "Hello", "id": "https://team.feishu.cn/wiki/W", "detail": "Wiki"}
    ]
    assert api.call.call_args.kwargs["body"]["wiki_filter"]["only_title"]
    assert api.call.call_args.kwargs["body"]["doc_filter"]["doc_types"] == [
        "DOCX",
        "WIKI",
    ]
    call("documents", cursor="p")
    assert api.call.call_args.kwargs["body"]["page_token"] == "p"
    api.routes["/vc/v1/meetings/search"] = {
        "items": [{"id": "123", "display_info": "<em>Title</em>"}]
    }
    assert call("meetings")["rows"][0]["title"] == "Title"
    filters = api.call.call_args.kwargs["body"]["meeting_filter"]
    assert filters["participant_ids"] == ["ou_test"]
    start, end = map(datetime.fromisoformat, filters["start_time"].values())
    assert (end.date() - start.date()).days == 6


@pytest.mark.parametrize(
    "url",
    [
        "http://feishu.cn/docx/X",
        "https://abc.feishu.cn.evil/docx/X",
        "https://u@feishu.cn/wiki/X",
        "https://feishu.cn/docx/../wiki/A",
        "https://feishu.cn/wiki/%2F",
    ],
)
def test_invalid_link(api, url):
    with pytest.raises(m.Problem, match="invalid_link"):
        selected(target=url)
    api.call.assert_not_called()


def test_wiki_and_direct_link_share_one_revision(api):
    wiki = selected()
    direct = selected(target="https://team.feishu.cn/docx/D?from=test")
    assert wiki["sourceID"] == direct["sourceID"]
    assert wiki["revision"] == direct["revision"]


def test_wiki_export(api):
    request = selected()
    result = call("export", **request)
    assert result["sourceID"] == "D" and "body" not in result
    assert base64.b64decode(result["data"]) == b"PK\x03\x04doc"
    api.routes["/wiki/v2/spaces/get_node"]["node"]["obj_type"] = "sheet"
    with pytest.raises(m.Problem, match="unsupported"):
        selected()


def test_meeting_export(api):
    api.routes[m.EXPORT + "/file/F/download"] = b"%PDF-note"
    request = selected("meeting", "123")
    assert request["format"] == "pdf" and request["sourceID"] == "123"
    assert base64.b64decode(call("export", **request)["data"]) == b"%PDF-note"
    api.routes["/vc/v1/notes/N"]["note"]["artifacts"] = []
    summary = selected("meeting", "123")
    assert summary["format"] == "md"
    assert base64.b64decode(call("export", **summary)["data"]).decode() == "摘要"
    api.routes["/drive/v1/permissions/M/members/auth"] = {"auth_result": False}
    with pytest.raises(m.Problem, match="export_forbidden"):
        call("export", **summary)


def test_no_fallback_on_denied_export(api):
    request = selected("meeting", "123")
    api.routes["/drive/v1/permissions/D/members/auth"] = {"auth_result": False}
    with pytest.raises(m.Problem, match="export_forbidden"):
        call("export", **request)
    assert all(
        c.args[0] not in {m.EXPORT, "/vc/v1/meetings/123/recording"}
        for c in api.call.call_args_list
    )


@pytest.mark.parametrize("field", ["account", "sourceID", "revision"])
def test_mismatch(api, field):
    request = selected()
    request[field] = "https://team.feishu.cn/docx/D"
    with pytest.raises(m.Problem, match="changed"):
        call("export", **request)
    assert all(c.args[0] != m.EXPORT for c in api.call.call_args_list)


def test_changed_during_download(api):
    request = selected()

    def respond(path, **kwargs):
        if kwargs.get("download"):
            api.routes["/docx/v1/documents/D/raw_content"]["content"] = "changed"
        return api.routes[path]

    api.call.side_effect = respond
    with pytest.raises(m.Problem, match="changed"):
        call("export", **request)


def test_bridge_sanitizes(api, monkeypatch, capsys):
    api.call.side_effect = m.Problem("missing_scope 99991679 SECRET")
    stdin = io.BytesIO(
        b'{"source":"feishu","operation":"materials","action":"documents"}'
    )
    monkeypatch.setattr(sys, "stdin", SimpleNamespace(buffer=stdin))
    assert onboarding.main() == 1
    assert json.loads(capsys.readouterr().out) == {
        "ok": False,
        "error": "missing_scope",
    }


def test_oauth_upgrade_preserves_scopes_and_user(monkeypatch, tmp_path):
    saved = {}
    monkeypatch.setattr(auth, "load", lambda *_: dict(saved))
    monkeypatch.setattr(auth, "save", lambda k, p, d: saved.update(d))
    monkeypatch.setattr(oauth.webbrowser, "open", lambda *a, **k: True)
    monkeypatch.setattr(oauth, "HTTPServer", lambda *a: MagicMock(code="test"))
    monkeypatch.setattr(
        oauth,
        "exchange",
        lambda d: {"access_token": "fake", "refresh_token": "rt", "expires": 10},
    )
    user = MagicMock(return_value=("cli_x", "one", "Name"))
    monkeypatch.setattr(oauth.UserTokenHTTP, "identity", user)
    oauth.login("cli_x", "fake", tmp_path, material_kind="document")
    assert not set(oauth.SCOPES).intersection(saved["scopes"])
    assert set(saved["scopes"]) == set(oauth.DOCUMENT_SCOPES)
    oauth.login("", "", tmp_path, material_kind="meeting")
    assert set(saved["scopes"]) == set(oauth.DOCUMENT_SCOPES + oauth.MEETING_SCOPES)
    oauth.login("cli_x", "fake", tmp_path)
    oauth.login("", "", tmp_path, material_kind="document")
    assert set(saved["scopes"]) == set(
        oauth.DOCUMENT_SCOPES + oauth.MEETING_SCOPES + oauth.OAUTH_SCOPES
    )
    user.return_value = ("cli_x", "two", "Other")
    with pytest.raises(m.Problem, match="account_changed"):
        oauth.login("", "", tmp_path, material_kind="document")
    assert saved["user"] == "one" and not (tmp_path / "settings.json").exists()


def test_material_authorization_keeps_existing_cli_chat_grant(monkeypatch, tmp_path):
    config = tmp_path / "settings.json"
    original = '{"app":"cli_x","user":"one","chats":["group1"]}'
    config.write_text(original)
    saved = {}
    monkeypatch.setattr(auth, "save", lambda k, p, d: saved.update(d))
    monkeypatch.setattr(oauth.webbrowser, "open", lambda *a, **k: True)
    monkeypatch.setattr(oauth, "HTTPServer", lambda *a: MagicMock(code="test"))
    monkeypatch.setattr(
        oauth,
        "exchange",
        lambda d: {"access_token": "fake", "refresh_token": "rt", "expires": 10},
    )
    monkeypatch.setattr(
        oauth.UserTokenHTTP, "identity", lambda *_: ("cli_x", "one", "Name")
    )
    oauth.login("cli_x", "fake", tmp_path, material_kind="meeting")
    assert set(saved["scopes"]) == set(oauth.MEETING_SCOPES + oauth.OAUTH_SCOPES)
    assert config.read_text() == original


def test_temporary_token_keeps_identity_and_limits_requests(monkeypatch, tmp_path):
    (tmp_path / "use-token").touch()
    monkeypatch.setattr(auth, "load", lambda *args: {"app": "cli_x", "token": "temp"})
    monkeypatch.setattr(
        m.UserTokenHTTP, "identity", lambda self: ("cli_x", "user", "Name")
    )
    session = m.Session(tmp_path)
    assert session.mode == "token"
    mock = MagicMock()
    monkeypatch.setattr(m.requests, "request", mock)
    response = mock.return_value.__enter__.return_value
    response.status_code = 200
    response.iter_content.return_value = [b'{"code":0,"data":{"res_units":[]}}']
    assert m.search(session, {"action": "documents"})["rows"] == []
    assert mock.call_args.args == (
        "POST",
        "https://open.feishu.cn/open-apis/search/v2/doc_wiki/search",
    )
    assert mock.call_args.kwargs["headers"]["Authorization"] == "Bearer temp"
    assert mock.call_args.kwargs["allow_redirects"] is False
    response.status_code = 403
    response.iter_content.return_value = [b'{"code":99991679,"msg":"secret"}']
    with pytest.raises(m.Problem) as exc:
        session.call("/test")
    assert m.provider_error(str(exc.value)) == "missing_scope"
    assert "secret" not in str(exc.value)
    response.status_code = 200
    monkeypatch.setattr(m, "MAX_BYTES", 5)
    response.iter_content.return_value = [b"PK\x03\x04", b"xx"]
    with pytest.raises(m.Problem, match="too_large"):
        session.call("/test", download=True)


def test_cli_calls_are_user_only_and_download_is_removed(monkeypatch, tmp_path):
    cli = MagicMock()
    cli.identity.return_value = ("cli_x", "u", "Name")
    monkeypatch.setattr(m, "OfficialCLI", lambda home: cli)
    session = m.Session(tmp_path)
    cli.call.return_value = {"identity": "bot", "data": {}}
    with pytest.raises(m.Problem, match="login_required"):
        session.call("/test")

    def write(*args):
        assert args[:5] == ("api", "GET", "/open-apis/test", "--as", "user")
        (tmp_path / args[-1]).write_bytes(b"%PDF-doc")
        return {"identity": "user"}

    cli.call.side_effect = write
    assert session.call("/test", download=True) == b"%PDF-doc"
    assert not list(tmp_path.iterdir())


def test_cli_account_switch_drops_response(api, monkeypatch):
    api.cli = True
    monkeypatch.setattr(
        m, "Session", MagicMock(side_effect=[api, SimpleNamespace(account="other")])
    )
    with pytest.raises(m.Problem, match="account_changed"):
        selected()
