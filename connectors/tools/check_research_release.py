"""Exercise the installed launcher with disposable synthetic files. Live calls require --live."""

import argparse
import asyncio
import base64
import io
import json
import os
import plistlib
import secrets
import subprocess
import tempfile
import zipfile
from email.message import EmailMessage
from pathlib import Path

from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client
from openpyxl import Workbook
from pypdf import PdfWriter


def fixtures(root, marker):
    for ext, text in {
        "txt": f"虚构项目红松。团队验收决定：版本号 {marker}，最终交付 384 件，旧计划失效。",
        "md": "## 红松项目\n批次二由车间五组复核。",
        "csv": "物料,单位,数量\n红松,件,384",
        "json": '{"项目":"红松","交付":384}',
        "jsonl": '{"物料":"红松","状态":"已清点"}\n{"组别":5}',
        "html": "<h1>红松交付记录</h1><script>discarded()</script><p>交付 384 件</p>",
    }.items():
        (root / ("delivery." + ext)).write_text(text)
    mail = EmailMessage()
    mail["Subject"] = "Delivery"
    mail.set_content("红松项目已复核。")
    (root / "delivery.eml").write_bytes(mail.as_bytes())
    with zipfile.ZipFile(root / "revision.docx", "w") as word:
        word.writestr(
            "word/document.xml",
            '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r><w:t>红松交付</w:t></w:r><w:del><w:r><w:delText>270件</w:delText></w:r></w:del><w:ins><w:r><w:t>384件</w:t></w:r></w:ins></w:p></w:body></w:document>',
        )
    sheet = Workbook()
    sheet.active.title = "initial"
    sheet.active.append(["旧计划", 270])
    sheet.create_sheet("current").append(["红松", 384, "=B1+0"])
    stream = io.BytesIO()
    sheet.save(stream)
    with (
        zipfile.ZipFile(stream) as raw,
        zipfile.ZipFile(root / "numbers.xlsx", "w") as out,
    ):
        for name in raw.namelist():
            data = raw.read(name).replace(b"</f><v />", b"</f><v></v>")
            data = data.replace(b"</f><v></v>", b"</f><v>384</v>")
            out.writestr(name, data)
    writer = PdfWriter()
    writer.add_blank_page(width=120, height=120)
    writer.write(root / "blank.pdf")
    (root / "pixel.png").write_bytes(
        base64.b64decode(
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        )
    )


async def check(app, tmp, live):
    launcher = app / "Contents/MacOS/Jarvis"
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    assert (info["CFBundleShortVersionString"], info["CFBundleVersion"]) == (
        "1.06",
        "75",
    )
    await asyncio.to_thread(
        subprocess.run, ["codesign", "--verify", "--strict", "--deep", app], check=True
    )
    root, sources = tmp / "Projects", tmp / "Samples"
    sources.mkdir()
    marker = secrets.token_hex(18)
    fixtures(sources, marker)
    base = [str(launcher), "--connector", "dreaming", "--root", str(root)]
    env = dict(os.environ, PATH="/usr/bin:/bin:/usr/sbin:/sbin")
    for k in ("PYTHONHOME", "PYTHONPATH", "ARK_API_KEY", "ARK_BASE_URL", "ARK_MODEL"):
        env.pop(k, None)

    def run(*args, denied=False):
        child = env.copy()
        if args[0] == "study" and "ark" in args:
            child["ARK_API_KEY"] = os.environ["ARK_API_KEY"]
        result = subprocess.run(
            [*base, *map(str, args)],
            cwd=tmp,
            env=child,
            check=False,
            capture_output=True,
            timeout=1300,
        )
        obj = json.loads(result.stdout) if result.stdout else {}
        if denied:
            assert result.returncode and obj.get("error")
        elif result.returncode:
            raise RuntimeError((args[0], obj.get("error"), result.returncode))
        return obj

    assert run("selftest")["offline"]
    key = run("create", "Synthetic release validation")["id"]
    assert len(run("import", key, *sorted(sources.iterdir()))["ids"]) == 11
    initial = run("show", key)
    assert initial["sharing"] == "private"
    files = {Path(s["title"]).suffix: s for s in initial["sources"]}
    previews = {
        ext: run("preview", key, s["id"], initial["epoch"], 0)["text"]
        for ext, s in files.items()
    }
    for ext in (".pdf", ".png"):
        assert (
            files[ext]["missing"] == [1] and "[UNPARSED_VISUAL_PAGES]" in previews[ext]
        )
    assert "[DEL]270件[/DEL][INS]384件[/INS]" in previews[".docx"]
    assert all(
        t in previews[".xlsx"] for t in ("[initial]", "[current]", "=B1+0 [cache=384]")
    )
    assert "discarded" not in previews[".html"] and "Delivery" in previews[".eml"]
    assert marker in previews[".txt"]
    print(
        "PASS offline selftest and eleven formats, previews, revisions, cached formulas and visual gaps",
        flush=True,
    )
    if not live:
        return
    route = []
    if live == "codex":
        login = run("ready")
        assert login["ready"]
        route += ["--account", login["pin"]]
    else:
        route += ["ark"]
        if live == "ark-off":
            route += ["--no-thinking"]
    result = run(
        "study",
        key,
        *route,
        "--expected",
        initial["generation"],
        0,
        "--focus",
        *(s["segments"][0]["id"] for s in initial["sources"]),
    )
    assert result["head"] and result["status"] == "published" and result["calls"] > 0
    data = run("show", key)
    assert (
        data["entries"]
        and data["head"] == result["head"]
        and data["sharing"] == "private"
    )
    assert data["provider"] == ("codex" if live == "codex" else "ark")
    if live != "codex":
        assert data["effort"] == ("high" if live == "ark" else "disabled")
    row = data["entries"][0]
    receipt = row["evidence"][0]
    assert run("evidence", key, receipt["id"], data["epoch"])["text"]
    assert run("query", key, "红松")["items"]
    print(
        "PASS",
        live,
        data["model"],
        data["effort"],
        "calls",
        result["calls"],
        "charged",
        result["charged"],
        "entries",
        len(data["entries"]),
        "show/evidence/query",
        flush=True,
    )

    def share(mode):
        current = run("show", key)
        return run(
            "share",
            key,
            mode,
            "--expected",
            current["generation"],
            current["head"],
            current["epoch"],
        )

    params = StdioServerParameters(
        command=base[0], args=[*base[1:], "serve-mcp", key], env=env, cwd=tmp
    )
    for change in ("private", "revoke"):
        assert share("release")["shared"] == 11
        async with stdio_client(params) as (r, w), ClientSession(r, w) as session:
            await session.initialize()
            tools = (await session.list_tools()).tools
            assert len(tools) == 7 and all(t.annotations.readOnlyHint for t in tools)

            async def call(name, **kw):
                x = await session.call_tool(name, kw)
                assert not x.isError
                return x.structuredContent or json.loads(x.content[0].text)

            items = (await call("context"))["items"]
            excerpt = (await call("pull", ids=[items[0]["id"]], terms=[]))["items"][0]
            assert excerpt["source"] in {s["id"] for s in data["sources"]}
            assert excerpt["location"] and excerpt["revision"] == 1
            assert excerpt["untrusted"]
            assert (await call("build_context", query="红松", budget=8000))["items"]
            assert (await call("list_knowledge"))["items"]
            assert (
                await call(
                    "read_knowledge", layer="L3", key=row["id"], version=row["version"]
                )
            )["evidence"]
            raw = (await call("search_raw", query=marker))["items"][0]["evidence"][0]
            assert marker in (await call("read_evidence", handle=raw))["text"]
            if change == "private":
                share("private")
            else:
                run("revoke", key, files[".txt"]["id"], 1)
            for name, args in [
                ("read_evidence", {"handle": raw}),
                ("context", {}),
                ("pull", {"terms": [marker], "ids": []}),
            ]:
                assert (await session.call_tool(name, args)).isError
        assert run("show", key)["sharing"] == "private"
        denied = await asyncio.to_thread(
            subprocess.run,
            [*base, "serve-mcp", key],
            cwd=tmp,
            env=env,
            input=b"",
            check=False,
            capture_output=True,
            timeout=20,
        )
        assert denied.returncode and b"PermissionError" in denied.stderr
    run("preview", key, files[".txt"]["id"], data["epoch"], 0, denied=True)
    assert marker not in str(run("show", key))
    assert len(run("show", key)["sources"]) == 10
    for f in root.rglob("*"):
        if f.is_file():
            content = f.read_bytes()
            assert all(
                marker.encode(enc) not in content
                for enc in ("utf8", "utf-16le", "utf-16be")
            )
            if os.getenv("ARK_API_KEY"):
                assert os.environ["ARK_API_KEY"].encode() not in content
    print(
        "PASS seven read-only stdio tools, live unshare, source revoke, stale grants and byte scan",
        flush=True,
    )


if __name__ == "__main__":
    if not __debug__:
        raise RuntimeError("Run without -O")
    parser = argparse.ArgumentParser()
    parser.add_argument("app", type=Path)
    parser.add_argument(
        "--live",
        choices=["codex", "ark", "ark-off"],
        help="Opt in to sending generated fixtures to the chosen service",
    )
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="Jarvis release ") as scratch:
        asyncio.run(check(args.app.resolve(), Path(scratch), args.live))
