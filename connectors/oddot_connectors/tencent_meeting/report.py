"""Explicitly selected Tencent Meeting participant workbooks. Retain one matching row."""

import re
import zipfile
from collections import Counter
from contextlib import closing
from datetime import datetime, time, timedelta
from pathlib import Path

from ..core import Item, digest, utc
from . import Problem, clean

HEADERS = {
    "name": (
        "参会用户名称",
        "参会者名称",
        "用户名称",
        "成员名称",
        "昵称",
        "参会人名称",
        "参会者昵称",
        "参会者姓名",
        "用户昵称",
        "姓名",
        "参会用户昵称",
        "参会成员名称",
        "参会用户",
    ),
    "first": ("首次入会时间", "入会时间", "首次进入会议时间"),
    "last": (
        "最后退会时间",
        "最后离会时间",
        "离会时间",
        "退会时间",
        "最后退出会议时间",
    ),
    "seconds": ("累计参会时长", "累计入会时长", "参会时长", "入会时长", "累计参会时间"),
    "times": ("入会次数", "参会次数"),
}


def timestamp(v):
    if not isinstance(v, datetime):
        try:
            v = datetime.fromisoformat(str(v).strip().replace("/", "-"))
        except ValueError:
            raise Problem("report_time") from None
    return int(v.timestamp())


def seconds(v, header):
    if isinstance(v, timedelta):
        return int(v.total_seconds())
    if isinstance(v, time):
        return 3600 * v.hour + 60 * v.minute + v.second
    s = str(v).strip()
    if re.fullmatch(r"\d+:[0-5]\d:[0-5]\d", s):
        h, m, t = map(int, s.split(":"))
        return h * 3600 + m * 60 + t
    m = re.fullmatch(r"(?:(\d+)小时)?(?:(\d+)分(?:钟)?)?(?:(\d+)秒)?", s)
    if s and m:
        return sum(int(n or 0) * k for n, k in zip(m.groups(), (3600, 60, 1)))
    if re.fullmatch(r"\d+(?:\.\d+)?", s):
        if "秒" in header:
            return round(float(s))
        if "分钟" in header:
            return round(float(s) * 60)
    return None


def read_report(path, member):
    import openpyxl

    if path.suffix.lower() != ".xlsx" or path.is_symlink() or not path.is_file():
        raise Problem("report_file")
    if path.stat().st_size > 16 * 1024**2 or not openpyxl.DEFUSEDXML:
        raise Problem("report_safety")
    with zipfile.ZipFile(path) as z:
        if (
            len(z.infolist()) > 1000
            or sum(i.file_size for i in z.infolist()) > 64 * 1024**2
        ):
            raise Problem("report_too_large")
    found = []
    title = ""
    meeting = ""
    recognized = False
    with closing(
        openpyxl.load_workbook(path, read_only=True, data_only=True, keep_links=False)
    ) as book:
        if len(book.worksheets) > 16:
            raise Problem("report_too_large")
        for sheet in book.worksheets:
            fields = {}
            for idx, row in enumerate(sheet.iter_rows(values_only=True, max_col=64)):
                if idx >= 50000:
                    raise Problem("report_too_large")
                if not fields:
                    cols = [str(c or "").strip() for c in row]
                    for i, v in enumerate(cols):
                        if v.rstrip("：:") in ("会议主题", "会议名称", "会议号"):
                            val = next((x for x in cols[i + 1 :] if x), "")
                            if v.startswith("会议号"):
                                meeting = val
                            else:
                                title = clean(val)
                    fields = {
                        k: i
                        for k, choices in HEADERS.items()
                        for i, x in enumerate(cols)
                        if re.split(r"[（(]", x)[0].strip() in choices
                    }
                    if not {"name", "first", "last"} <= fields.keys():
                        fields = {}
                    else:
                        recognized = True
                    continue
                if str(row[fields["name"]] or "").strip() != member:
                    continue
                start, end = (timestamp(row[fields[k]]) for k in ("first", "last"))
                if end < start:
                    raise Problem("report_time")
                duration = None
                if "seconds" in fields:
                    i = fields["seconds"]
                    duration = seconds(row[i], cols[i])
                times = None
                if "times" in fields and str(row[fields["times"]]).isdigit():
                    times = int(row[fields["times"]])
                if duration is not None and (
                    duration < 0 or duration > end - start + 60
                ):
                    raise Problem("report_duration")
                found.append((start, end, times, duration))
    if not recognized:
        raise Problem("report_schema")
    if len(found) != 1:
        raise Problem("member_ambiguous" if found else "member_missing")
    start, end, times, duration = found[0]
    return Item(
        "attendance-" + digest(f"{meeting or title}|{start}|{member}"),
        utc(start),
        title or "腾讯会议 · 参会报表",
        "",
        "我",
        meta={
            "kind": "attendance",
            "time_basis": "report_first_join",
            "last_leave": utc(end),
            "join_count": times,
            "seconds": duration,
            "identity_basis": "user_selected_display_name",
            "attendance_verified": False,
            "partial": duration is None,
        },
    )


class Reports:
    def __init__(self, paths, member):
        self.paths = tuple(Path(p).expanduser() for p in paths)
        self.member = member.strip()
        if not self.member or not self.paths:
            raise Problem("member_required")
        self.counts = Counter()
        self.as_of = {}

    def identity(self):
        return "tencent-report:" + digest(self.member)

    def items(self, limit, previous):
        rows = {}
        self.counts.clear()
        for p in self.paths:
            item = read_report(p, self.member)
            if item.id in rows and rows[item.id] != item:
                raise Problem("report_conflict")
            rows[item.id] = item
            if len(rows) > limit:
                raise Problem("too_many_records")
        self.counts["attendance"] = len(rows)
        for key, item in rows.items():
            yield previous[key] if previous.get(key) == item else item
