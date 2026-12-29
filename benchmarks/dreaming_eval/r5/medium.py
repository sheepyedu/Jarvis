"""Real paid studies on identical pre-publication SQLite copies. Keep work private."""

import asyncio
import json
import os
import shutil
import sys
from pathlib import Path

from corpus import corpus

from jarvis_connectors.dreamhost.ledger import Project
from jarvis_connectors.dreamhost.service import study


async def main(pool, root, mode):
    base = root / "base"
    if mode == "init":
        p = Project.create(base, "R5")
        p.add(p.version(), corpus(pool))
        (base / "key").write_text(p.id)
        s = await p.snapshot()
        print(
            len(s.sources), len(s.chunks), sum(len(c.text) for c in s.chunks.values())
        )
        return
    target = root / mode
    if not target.exists():
        shutil.copytree(base, target)
    p = Project(target, (base / "key").read_text())
    if p.version().head:
        return
    metrics = await study(
        p,
        "ark" if mode == "ark" else "codex",
        legacy_index=mode == "legacy",
        calls=20 if mode == "ark" else 48,
        progress=lambda x: print(json.dumps(x), flush=True),
        brief="维护简洁中文研究导航。分清假设与事实，区分口径、日期、主体，追踪跨材料关系、例外和矛盾。优先用工具覆盖原件，文中用 [N] 标出文档号。",
    )
    (target / "metrics.json").write_text(json.dumps(metrics, indent=2) + "\n")


if __name__ == "__main__":
    os.umask(0o077)
    asyncio.run(main(Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]))
