"""Repeat the same dynamic script with fresh database, grant and sentinel every time."""

import asyncio
import secrets
import sys

from freeze import save
from gates import dynamic
from r2 import TRACKS, root
from size import fingerprint


async def main(track):
    from dreamlite import select

    dest = root() / "gates" / track
    revision = fingerprint()
    for i in (1, 2):
        result = dest / f"replay-{i}.json"
        if result.exists():
            continue
        work = dest / ("replay-" + secrets.token_hex(5))
        work.mkdir()
        d = await dynamic(select(track), work)
        save(result, {"revision": revision, "data": d})
        print(track, i, d["sizes"], d["old_hidden"], d["restored"], flush=True)


if __name__ == "__main__":
    for t in sys.argv[1:]:
        if t not in TRACKS:
            raise ValueError(t)
        asyncio.run(main(t))
