"""Tests for Gmail App Password IMAP mode and Feishu built-in OAuth 2.0 auto-refresh."""

import json
import time
from pathlib import Path
from unittest.mock import MagicMock

import pytest

from jarvis_connectors import auth, cli
from jarvis_connectors.feishu import oauth as feishu_oauth
from jarvis_connectors.feishu.transport import Problem
from jarvis_connectors.gmail import GmailImap
from jarvis_connectors.jarvis import onboarding as setup


def test_gmail_imap_normalizes_identity_and_strips_spaces():
    reader = GmailImap("User@Gmail.com ", " abcd efgh ijkl mnop ")
    assert reader.identity() == "user@gmail.com"
    assert reader.host == "imap.gmail.com"
    assert reader.port == 993
    assert reader.password == "abcdefghijklmnop"
    with pytest.raises(RuntimeError, match="imap_address"):
        GmailImap("not-an-email", "abcdefghijklmnop")


def test_gmail_app_password_login_saves_and_connects(monkeypatch):
    saved = {}
    checked = []

    class FakeStore:
        def check_account(self, name, ident):
            checked.append((name, ident))

    monkeypatch.setattr("jarvis_connectors.core.Store", FakeStore)
    monkeypatch.setattr(GmailImap, "items", lambda self, limit, prev: iter([]))
    monkeypatch.setattr(auth, "save", lambda kind, profile, data: saved.update(kind=kind, profile=profile, data=data))
    monkeypatch.setattr(auth, "load", lambda kind, profile: saved["data"])

    auth.gmail_app_password_login("Alice@Gmail.com", "aaaa bbbb cccc dddd", "default")
    assert checked == [("gmail:default", "alice@gmail.com")]
    assert saved["kind"] == "gmail"
    assert saved["data"]["mode"] == "imap"
    assert saved["data"]["password"] == "aaaabbbbccccdddd"

    reader = cli.connect("gmail", "default")
    assert isinstance(reader, GmailImap)
    assert reader.identity() == "alice@gmail.com"


def test_feishu_oauth_callback_and_exchange(monkeypatch):
    assert feishu_oauth.callback("/feishu/callback?state=s1&code=c1", "s1") == "c1"
    assert feishu_oauth.callback("/feishu/callback?state=wrong&code=c1", "s1") is None
    assert feishu_oauth.callback("/feishu/callback?state=s1&error=access_denied", "s1") == ""
    assert feishu_oauth.callback("/other?state=s1&code=c1", "s1") is None

    mock_resp = MagicMock(status_code=200)
    mock_resp.json.return_value = {
        "code": 0,
        "access_token": "u-new",
        "refresh_token": "rt-new",
        "expires_in": 7200,
    }
    monkeypatch.setattr(feishu_oauth.requests, "post", lambda *a, **k: mock_resp)
    tok = feishu_oauth.exchange({"grant_type": "authorization_code"})
    assert tok["access_token"] == "u-new"
    assert tok["refresh_token"] == "rt-new"
    assert tok["expires"] > time.time() + 7000

    bad_resp = MagicMock(status_code=200)
    bad_resp.json.return_value = {"code": 20003, "error_description": "invalid"}
    monkeypatch.setattr(feishu_oauth.requests, "post", lambda *a, **k: bad_resp)
    with pytest.raises(Problem, match="feishu_token_error"):
        feishu_oauth.exchange({"grant_type": "refresh_token"})


def test_feishu_oauth_get_token_auto_refresh(tmp_path: Path, monkeypatch):
    store = {
        "mode": "oauth",
        "app": "cli_demo",
        "secret": "sec_demo",
        "token": "old-tok",
        "refresh_token": "old-rt",
        "expires": time.time() - 10,
    }
    saved = []
    monkeypatch.setattr(auth, "load", lambda k, p: dict(store))
    monkeypatch.setattr(auth, "save", lambda k, p, d: (store.update(d), saved.append(dict(d))))
    monkeypatch.setattr(
        feishu_oauth,
        "exchange",
        lambda payload: {
            "access_token": "fresh-tok",
            "refresh_token": "fresh-rt",
            "expires": time.time() + 7200,
        },
    )
    assert feishu_oauth.get_token(tmp_path) == "fresh-tok"
    assert len(saved) == 1
    assert store["refresh_token"] == "fresh-rt"
    # Subsequent call while fresh should NOT refresh again.
    assert feishu_oauth.get_token(tmp_path) == "fresh-tok"
    assert len(saved) == 1


def test_feishu_get_token_legacy_manual_token(tmp_path: Path, monkeypatch):
    monkeypatch.setattr(auth, "load", lambda k, p: {"app": "cli_demo", "token": "manual-tok"})
    assert feishu_oauth.get_token(tmp_path) == "manual-tok"


def test_onboarding_dispatches_gmail_app_and_feishu_oauth(monkeypatch):
    calls = []
    monkeypatch.setattr(auth, "gmail_app_password_login", lambda email, pw, profile: calls.append(("gmail", email, pw, profile)))
    monkeypatch.setattr(feishu_oauth, "login", lambda app_id, secret: calls.append(("feishu", app_id, secret)))
    assert setup.handle({"source": "gmail", "operation": "gmail_app", "account": "u@gmail.com", "secret": "pw123"}) == {}
    assert setup.handle({"source": "feishu", "operation": "feishu_oauth", "account": "cli_x", "secret": "sec_y"}) == {}
    assert calls == [
        ("gmail", "u@gmail.com", "pw123", "default"),
        ("feishu", "cli_x", "sec_y"),
    ]
