"""Local wall time, explicit offsets and DST through actual connector APIs."""

import os
import time
from datetime import datetime

import pytest

from jarvis_connectors import browser, github, messages, x
from jarvis_connectors.feishu import query
from jarvis_connectors.tencent_meeting import report


@pytest.fixture(
    params=["America/Los_Angeles", "Asia/Shanghai", "Asia/Kathmandu", "UTC"]
)
def zone(request):
    old = os.environ.get("TZ")
    try:
        os.environ["TZ"] = request.param
        time.tzset()
        yield request.param
    finally:
        if old is None:
            os.environ.pop("TZ", None)
        else:
            os.environ["TZ"] = old
        time.tzset()


@pytest.mark.parametrize("day", ["2026-12-21", "2026-07-21"])
def test_sources_local_and_offset(zone, day, tmp_path):
    local = day + "T00:00:00"
    offset = {
        "America/Los_Angeles": "-08:00" if day[5:7] == "12" else "-07:00",
        "Asia/Shanghai": "+08:00",
        "Asia/Kathmandu": "+05:45",
        "UTC": "+00:00",
    }[zone]
    seconds = int(datetime.fromisoformat(local + offset).timestamp())
    fixed = int(datetime.fromisoformat(local + "+02:00").timestamp())
    for parse in (browser.millis, github.millis, messages.millis, query.ms):
        assert parse(local) == seconds * 1000
        assert parse(local + "+02:00") == fixed * 1000
    for render in (browser.fmt, github.fmt, messages.formatted, query.fmt, x.fmt):
        value = render(seconds * 1000)
        assert value.startswith(local) and value.endswith(offset)
        assert int(datetime.fromisoformat(value).timestamp()) == seconds
    assert (
        report.timestamp(local)
        == report.timestamp(datetime.fromisoformat(local))
        == seconds
    )
    assert report.timestamp(local + "+02:00") == fixed
    c = x.XConnector(tmp_path)
    c.bind("alice", ["post"])
    c.accept(
        "alice",
        "post",
        [
            {
                "id": "123",
                "kind": "post",
                "author": "alice",
                "text": "sample",
                "published": local + offset,
            }
        ],
    )
    assert len(c.search(start=local, end=day + "T00:00:01")) == 1
    assert not c.search(end=local)
    assert len(c.search(start=local + offset)) == 1
