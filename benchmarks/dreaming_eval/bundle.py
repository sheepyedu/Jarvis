"""Real signed Jarvis + stdio. 'default' sends four articles, explicit providers send two."""

import asyncio
import json
import os
import sys
import tempfile
from pathlib import Path

from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client
from run import PROBES, prepare


async def check(binary, provider, pool, root, out, options):
    args = ["--connector", "dreaming", "--root", str(root)]

    async def command(*tail):
        env = os.environ.copy()
        if tail[0] != "study" or provider != "ark":
            env.pop("ARK_API_KEY", None)
        proc = await asyncio.create_subprocess_exec(
            binary, *args, *tail, env=env, stdout=asyncio.subprocess.PIPE
        )
        data, _ = await proc.communicate()
        if proc.returncode:
            raise RuntimeError(tail[0])
        if "--progress" in tail:
            lines = data.splitlines()
            metrics = json.loads(lines[-1])
            assert [json.loads(line)["progress"] for line in lines[:-1]] == metrics[
                "events"
            ]
            return metrics
        return json.loads(data)

    paths, samples = prepare(pool, root)
    p = (await command("create", "Telecom"))["id"]
    receipt = await command("selftest")
    full = provider == "default"
    start = 0 if full else 2
    ids = (await command("import", p, *paths[start:]))["ids"]
    if full:
        ready = await command("ready")
        assert ready["ready"] and ready["login"] == "chatgpt"
        preview = await command("preview", p, ids[0], "0", "0")
        assert preview["text"] == paths[0].read_text()
        state = await command("show", p)
        metrics = await command(
            "study",
            p,
            "--expected",
            str(state["generation"]),
            str(state["head"]),
            "--progress",
            "--account",
            ready["pin"],
        )
        assert (
            metrics["model"] == "gpt-6.3-astra"
            and metrics["events"][0]["effort"] == "high"
        )
    else:
        metrics = await command("study", p, provider, *options)
    report = {"samples": samples[start:], "selftest": receipt, "study": metrics}

    def save():
        out.write_text(json.dumps(report, indent=2) + "\n")

    save()
    show = await command("show", p)
    assert show["head"] == 1 and show["entries"]
    report["entries"] = len(show["entries"])
    originals = [path.read_text() for path in paths[start:]]
    refs = {ref["id"] for e in show["entries"] for ref in e["evidence"]}
    for ref in refs:
        assert (await command("evidence", p, ref, "0"))["text"] in originals
    report["verified_ui_chunks"] = len(refs)
    if "sharing" in show:
        assert show["sharing"] == "private"
        count = await command(
            "share",
            p,
            "release",
            "--expected",
            str(show["generation"]),
            str(show["head"]),
            str(show["epoch"]),
        )
        assert count["shared"] == len(ids)
        report["explicit_share"] = True
    server = StdioServerParameters(command=binary, args=[*args, "serve-mcp", p])
    async with (
        stdio_client(server) as (read, write),
        ClientSession(read, write) as client,
    ):
        await client.initialize()
        tools = (await client.list_tools()).tools
        assert len(tools) == 5 and all(t.annotations.readOnlyHint for t in tools)

        async def call(tool, **kw):
            response = await client.call_tool(tool, kw)
            assert not response.isError
            return response.structuredContent or json.loads(response.content[0].text)

        row = (await call("list_knowledge"))["items"][0]
        await call(
            "read_knowledge", layer=row["layer"], key=row["id"], version=row["version"]
        )
        raw = await call("search_raw", query="2192")
        revoked = next(r["evidence"][0] for r in raw["items"] if "2192" in r["text"])
        report["budgets"] = {}
        for budget in [1100, 8000]:
            packet = await call(
                "build_context",
                query="中国电信2021年上半年经营收入和营收口径是否一致",
                budget=budget,
            )
            handles = {h for r in packet["items"] for h in r.get("evidence", [])}
            expanded = set()
            for h in handles:
                text = (await call("read_evidence", handle=h))["text"]
                expanded.add(originals.index(text))
            report["budgets"][budget] = {
                "handles": len(handles),
                "expanded": sorted(expanded),
                "both": {2 - start, 3 - start} <= expanded,
                "cursor": bool(packet.get("next_cursor")),
            }
        if full:
            report["grid"] = {}
            cursor = None
            for budget in (1100, 8000):
                records = {}
                for slug, query, gold in PROBES:
                    packet = await call(
                        "build_context", query=query, budget=budget, limit=8
                    )
                    found = set()
                    results = []
                    for _ in range(12):
                        for h in {
                            h
                            for row in packet["items"]
                            for h in row.get("evidence", [])
                        }:
                            page = await call("read_evidence", handle=h)
                            found.add(originals.index(page["text"]))
                        results.append(
                            {
                                "expanded": sorted(found),
                                "hit": all(i in found for i, _ in gold),
                            }
                        )
                        if not packet.get("next_cursor"):
                            break
                        cursor = packet["next_cursor"]
                        packet = await call(
                            "build_context", cursor=cursor, budget=budget
                        )
                    records[slug] = results
                report["grid"][budget] = records
            save()
        await command("revoke", p, ids[-1], "1")
        result = await client.call_tool("read_evidence", {"handle": revoked})
        assert result.isError and "2192" not in str(result.content)
        report["revoked_handle_rejected"] = True
        if full and cursor:
            page = await client.call_tool("build_context", {"cursor": cursor})
            assert page.isError
            report["revoked_cursor_rejected"] = True
    state = await command("show", p)
    assert (
        state["head"] == 0
        and state["epoch"] == 1 + int(report.get("explicit_share", False))
        and not state["entries"]
    )
    report["rollback_head"] = state["head"]
    save()


if __name__ == "__main__":
    _, binary, provider, pool, out, *options = sys.argv
    with tempfile.TemporaryDirectory() as root:
        asyncio.run(check(binary, provider, Path(pool), Path(root), Path(out), options))
