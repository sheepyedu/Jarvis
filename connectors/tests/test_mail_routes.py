"""Synthetic addresses, fake sockets and sanitized background outcomes."""

import json
import socket
import ssl
import sys
from unittest.mock import MagicMock, Mock

import pytest

from jarvis_connectors import cli, mail
from jarvis_connectors.jarvis import portable, silent


def endpoint(family, index):
    addr = (
        (f"192.0.2.{index}", 993)
        if family == socket.AF_INET
        else (f"2001:db8::{index}", 993, 0, 0)
    )
    return family, socket.SOCK_STREAM, 6, "", addr


@pytest.mark.parametrize("family", [socket.AF_INET, socket.AF_INET6])
@pytest.mark.parametrize(
    "failure", [ssl.SSLEOFError, ConnectionResetError, TimeoutError]
)
def test_tls_retry_preserves_original_hostname(monkeypatch, family, failure):
    other = socket.AF_INET6 if family == socket.AF_INET else socket.AF_INET
    first, second, fallback = (
        endpoint(family, 1),
        endpoint(family, 2),
        endpoint(other, 3),
    )
    rows = [first, first, second, fallback]
    monkeypatch.setattr(socket, "getaddrinfo", lambda *a, **kw: rows)
    assert mail._addresses("imap.example.org", 993) == [first, fallback, second]
    sockets = [MagicMock(), MagicMock()]
    for raw in sockets:
        raw.__enter__.return_value = raw
    create = Mock(side_effect=sockets)
    monkeypatch.setattr(socket, "socket", create)
    obj = object.__new__(mail._VerifiedIMAP)
    obj.host, obj.port = "imap.example.org", 993
    obj.ssl_context = Mock()
    expected = Mock()
    obj.ssl_context.wrap_socket.side_effect = [failure(), expected]
    assert obj._create_socket(25) is expected
    sockets[0].connect.assert_called_once_with(first[4])
    sockets[1].connect.assert_called_once_with(fallback[4])
    assert sockets[0].__exit__.called
    for call in obj.ssl_context.wrap_socket.call_args_list:
        assert call.kwargs == {"server_hostname": obj.host}
    expected.settimeout.assert_called_once_with(25)


@pytest.mark.parametrize("failure", [ssl.SSLCertVerificationError, ssl.SSLError])
def test_tls_policy_failure_is_terminal(monkeypatch, failure):
    rows = [endpoint(socket.AF_INET, 1), endpoint(socket.AF_INET6, 2)]
    monkeypatch.setattr(socket, "getaddrinfo", lambda *a, **kw: rows)
    factory = MagicMock()
    monkeypatch.setattr(socket, "socket", factory)
    obj = object.__new__(mail._VerifiedIMAP)
    obj.host, obj.port, obj.ssl_context = "imap.example.org", 993, Mock()
    obj.ssl_context.wrap_socket.side_effect = failure()
    with pytest.raises(failure):
        obj._create_socket(25)
    assert factory.call_count == 1


@pytest.mark.parametrize(
    "error,status",
    [
        ("SSLEOFError", 69),
        ("ConnectionResetError", 69),
        ("gaierror", 69),
        ("SSLCertVerificationError", 70),
        ("SSLError", 70),
        ("imap_login_rejected", 79),
    ],
)
def test_mail_background_status(monkeypatch, error, status):
    def failed():
        print(json.dumps({"error": error}), file=sys.stderr)
        return 1

    monkeypatch.setattr(silent, "disable_prompts", lambda: None)
    monkeypatch.setattr(cli, "main", failed)
    assert portable.unattended(["sync", "gmail"]) == status
