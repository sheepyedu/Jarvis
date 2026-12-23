import io
import json
import struct
from datetime import datetime

import pytest
from openpyxl import Workbook

from jarvis_connectors.core import Store
from jarvis_connectors.tencent_meeting import Local, Problem, clean, movie
from jarvis_connectors.tencent_meeting.__main__ import parser, run
from jarvis_connectors.tencent_meeting.report import Reports, seconds


def box(kind, data):
    return struct.pack(">I4s", len(data) + 8, kind) + data


def mp4(version=0, created=3882844800):
    fmt = ">B3xIIII" if version == 0 else ">B3xQQIQ"
    header = struct.pack(fmt, version, created, 0, 1000, 3150)
    return box(b"mdat", b"ignored") + box(b"moov", box(b"mvhd", header))


@pytest.mark.parametrize("version", [0, 1])
def test_movie_header(version):
    raw = mp4(version)
    assert movie(io.BytesIO(raw), len(raw)) == (1800000000, 3.15)
    with pytest.raises(Problem, match="invalid_mp4"):
        movie(io.BytesIO(raw[:-1]), len(raw) - 1)


def test_folder(tmp_path):
    p = tmp_path / "2026-07-04 04.33.09"
    p.mkdir()
    f = p / "meeting_quick_record.mp4"
    f.write_bytes(mp4(created=0))
    (p / "ignore.mp4").symlink_to(f)
    (p / "record.wemta").write_bytes(b"x")
    (item,) = Local(tmp_path).items(10, {})
    assert item.meta["time_basis"] == "folder_local_time"
    assert item.meta["kind"] == "quick_record" and not item.meta["attendance_verified"]
    assert "meeting_quick_record" not in repr(item)
    assert not item.body


def test_sync_and_safety(tmp_path):
    store = Store(tmp_path / "store")
    folder = tmp_path / "source"
    folder.mkdir()
    f = folder / "example.mp4"
    f.write_bytes(mp4())

    def cmd(op, *more):
        return run(parser().parse_args([op, *more]), store)

    args = ["--folder", str(folder)]
    assert cmd("probe", *args)["records"] == 1 and not cmd("status")["cache"]
    assert cmd("sync", *args)["records"] == 1
    assert cmd("sync", *args)["reused"] == 1
    (row,) = cmd("search", "--kind", "recording")
    assert cmd("get", row["id"]) == row
    f.write_bytes(b"broken")
    with pytest.raises(Problem, match="invalid_mp4"):
        cmd("sync", *args)
    assert cmd("search") == [row]
    f.unlink()
    with pytest.raises(Problem, match="confirm_snapshot_removal"):
        cmd("sync", *args)
    assert cmd("search") == [row]
    assert cmd("sync", *args, "--replace")["records"] == 0
    with pytest.raises(Problem, match="confirm_scope_change"):
        cmd("sync", *args, "--calendar")
    cmd("purge", "--confirm")
    assert not cmd("status")["cache"]


def test_selected_snapshots(tmp_path):
    class DB:
        def status(self):
            return [
                {"source": x + ":default", "last_ok": "then"}
                for x in ["calendar", "usage"]
            ]

        def search(self, name, *args, **kwargs):
            if name.startswith("usage"):
                return [
                    {
                        "id": "s",
                        "title": "x",
                        "updated": "t",
                        "meta": {"bundle_id": x, "end": "e", "seconds": 5},
                    }
                    for x in ["com.tencent.meeting", "com.tencent.meeting.fake"]
                ]
            return [
                {
                    "id": x,
                    "title": "meeting 密码 1234",
                    "body": x,
                    "updated": "t",
                    "meta": {"end": "e"},
                }
                for x in [
                    "https://meeting.tencent.com/dm/test",
                    "https://meeting.qq.com.example.org/",
                ]
            ]

        def options(self, name):
            return {}

    rows = list(Local(tmp_path, usage=True, calendar=True, store=DB()).items(10, {}))
    assert [r.meta["kind"] for r in rows] == ["calendar_invite", "app_usage"]
    assert "1234" not in repr(rows) and "https" not in repr(rows)
    assert "123 456 789" not in clean("腾讯会议 123 456 789")


def book(path, duplicate=False):
    wb = Workbook()
    sheet = wb.active
    sheet.append(["会议主题", "产品评审 https://meeting.tencent.com/x"])
    sheet.append(["会议号", "123456789"])
    sheet.append(
        [
            "参会用户名称",
            "首次入会时间",
            "最后退会时间",
            "入会次数",
            "累计参会时长（秒）",
        ]
    )
    row = ["TestSelf", datetime(2026, 7, 4, 9), datetime(2026, 7, 4, 10), 2, 1700]
    sheet.append(row)
    sheet.append([("TestSelf" if duplicate else "Other"), *row[1:]])
    wb.save(path)


def test_report(tmp_path):
    p = tmp_path / "input.xlsx"
    book(p)
    src = Reports([p, p], "TestSelf")
    (item,) = src.items(100, {})
    assert item.meta["seconds"] == 1700 and item.meta["join_count"] == 2
    assert (
        item.updated == "2026-07-04T01:00:00+00:00"
        and item.meta["last_leave"] == "2026-07-04T02:00:00+00:00"
    )
    assert item.meta["attendance_verified"] is False
    assert not any(
        x in json.dumps(vars(item)) for x in ("TestSelf", "Other", "https", "123456789")
    )
    assert seconds("01:12:34", "") == 4354 and seconds("1小时12分34秒", "") == 4354
    assert seconds(20, "累计参会时长") is None


@pytest.mark.parametrize(
    "duplicate,member,code",
    [(True, "TestSelf", "member_ambiguous"), (False, "absent", "member_missing")],
)
def test_ambiguous(tmp_path, duplicate, member, code):
    path = tmp_path / "participants.xlsx"
    book(path, duplicate)
    with pytest.raises(Problem, match=code):
        list(Reports([path], member).items(10, {}))
