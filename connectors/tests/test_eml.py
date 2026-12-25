import hashlib

import pytest

from jarvis_connectors.core import Store
from jarvis_connectors.mail import Eml, parse


@pytest.mark.parametrize("newline", [b"\n", b"\r\n"], ids=["lf", "crlf"])
def test_headerless_eml_keeps_previous_snapshot(tmp_path, newline):
    path = tmp_path / "mail.eml"
    source = Eml(path)
    store = Store(tmp_path)
    name = "eml:archive"
    raw = newline.join([b"From: sender@example.com", b"Subject: Valid", b"", b"hello"])
    path.write_bytes(raw)
    store.sync(name, source)
    before = list(store.search(name))
    (record,) = before
    assert record["id"] == hashlib.sha256(raw).hexdigest()
    assert record["title"] == "Valid"
    assert record["body"] == "hello"

    path.write_bytes(newline.join([b"not mail", b"", b"Time: 10"]))
    with pytest.raises(RuntimeError, match="^invalid_message$"):
        store.sync(name, source)
    assert store.status()[0]["last_error"] == "invalid_message"
    assert list(store.search(name)) == before


def test_only_local_import_requires_headers(tmp_path):
    raw = b"\r\nTime: 10"
    assert parse(raw, "remote").id == "remote"
    path = tmp_path / "mail.eml"
    path.write_bytes(raw)
    with pytest.raises(RuntimeError, match="^invalid_message$"):
        list(Eml(path).items(1, {}))
