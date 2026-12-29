"""Review both immutable release prefixes. Read evidence from a private SQLite copy."""

import asyncio
import json
import shutil
import sys
import tempfile
from pathlib import Path

from score import landing

from jarvis_connectors.dreamhost.ledger import Project
from jarvis_connectors.dreamhost.service import Reader


async def audit(root, n):
    with tempfile.TemporaryDirectory() as folder:
        key = (root / "project").read_text()
        p = Project(Path(folder), key)
        shutil.copyfile(root / p.path.name, p.path)
        with p.connection(write=True) as db:
            db.execute("DELETE FROM releases WHERE id>?", (n,))
            db.execute("UPDATE project SET head=?", (n,))
        s = await p.snapshot()
        r = await Reader.open(p)
        handles = windows = 0
        # Verify every receipt window, including chunks beyond the first 16.
        by_key = r.index.chunks
        for page in s.pages:
            if not page.citations:
                continue
            start = 0
            expected = [by_key[c.key].text for c in page.citations]
            actual = []
            while start is not None:
                row = await r.call(
                    "read_knowledge",
                    layer="L3",
                    key=str(page.wiki_id),
                    version=page.version,
                    citation_start=start,
                )
                windows += 1
                for h in row["evidence"]:
                    data = await r.call("read_evidence", handle=h)
                    actual.append(data["text"])
                    handles += 1
                start = row["next_citation"]
            assert sorted(actual) == sorted(expected)
        r.close()
        return {"windows": windows, "verified": handles, "landing": landing(s)}


if __name__ == "__main__":
    path = Path(sys.argv[1])
    print(json.dumps([asyncio.run(audit(path, n)) for n in (1, 2)], indent=2))
