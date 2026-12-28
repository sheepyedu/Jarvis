"""Import a manually verified on-screen post permalink via a local JSON record."""

import re

from .engine import Problem, handle


def import_visible(c, record):
    if not record.get("account") or not record.get("url"):
        raise Problem("bad_observation")
    matched = re.fullmatch(
        r"https://x\.com/([A-Za-z0-9_]{1,15})/status/([0-9]{1,20})", record["url"]
    )
    if not matched:
        raise Problem("bad_permalink")
    category = record["kind"]
    if category not in ("post", "reply", "bookmark", "like"):
        raise Problem("bad_category")
    return c.accept(
        handle(record["account"]),
        category,
        [
            {
                "id": matched[2],
                "kind": category,
                "author": matched[1],
                "text": record.get("text", ""),
                "partial": True,
                "published": record.get("published"),
            }
        ],
        origin="manual",
    )
