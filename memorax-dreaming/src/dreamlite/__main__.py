"""Tool-free, memory-only foreground process."""

import asyncio
import json
import sys

from . import select
from .store import pack

if __name__ == "__main__":
    request = json.load(sys.stdin)
    track = select(request.pop("track"))
    print(pack(asyncio.run(track.answer(**request, tools=False))))
