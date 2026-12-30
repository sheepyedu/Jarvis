"""Jarvis --connector dreaming. Stdio is either one JSON result or MCP, never both."""

from __future__ import annotations

import argparse
import asyncio
import json
import os
import shutil
import signal
import sys
from contextlib import closing
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace

from dreaming import StorageConflictError
from dreaming.agent.runtime import ResearchError, open_thread

from .anchors import locate
from .ledger import Project, ReplacementRequired
from .lite import ENGINE, study
from .service import DEFAULT_PROVIDER, MODELS, Reader, server, settings

ROOT = Path.home() / "Library/Application Support/Jarvis/Research"


async def show(project):
    version = project.version()
    token = f"show-v3:{version.generation}:{version.grant_epoch}:{version.share_epoch}:{version.head}"
    cached = project.cached("show", token)
    if cached:
        data = json.loads(cached)
        if project.version().share_epoch != version.share_epoch:
            raise StorageConflictError("Refresh project")
        project.check(version)
        return data
    s = await project.snapshot()
    chunks = s.chunks
    pages = {p.wiki_id: p for p in s.pages}
    segments = {}
    sharing, shared_head, shared = project.shared()
    sources, entries = [], []
    numbers = {}
    for i, doc in s.vault().docs.items():
        source = str(doc.chunks[0].input_id)
        numbers.setdefault(source, []).append(i)
        segments.setdefault(source, []).append(
            {
                "id": doc.id,
                "number": i,
                "chars": len(doc.text),
                "covered": s.covered(doc.id),
            }
        )
    for key, material in s.sources.items():
        sources.append(
            {
                "id": key,
                "title": material.title,
                "segments": segments[key],
                "historical": key in s.superseded,
                "superseded_by": s.superseded.get(key),
                "revision": s.manifest[key],
                "published": key in s.published,
                "shared": key in shared,
                "missing": list(material.missing_pages),
                "documents": numbers[key],
                "chars": len(material.text),
                "covered": sum(
                    s.covered(d)
                    for d, c in s.library.items()
                    if str(c[0].input_id) == key
                ),
            }
        )

    def cite(ref, numbers=None):
        c = chunks[ref.key]
        src = s.sources[str(c.input_id)]
        a, b = c.source_spans[0]
        return {
            "id": c.chunk_id,
            "number": (numbers or {}).get(c.document_id),
            "title": ("[历史口径] " if str(c.input_id) in s.superseded else "")
            + src.title,
            "location": src.locate(a, b),
            "start": a,
            "end": b,
        }

    for page in sorted(s.pages, key=lambda p: p.page_id):
        ordered, hits = locate(page, chunks, pages)
        entries.append(
            {
                "id": str(page.wiki_id),
                "title": f"W{page.page_id} · {page.title}",
                "body": page.body,
                "version": page.version,
                "kind": page.page_type,
                "documents": dict(page.documents),
                "links": [str(x) for x in page.links],
                "anchors": [
                    {
                        "number": n,
                        "linked": bool(rows and not page.citations),
                        "chunk": rows[0][0] if rows else None,
                        "offset": rows[0][1] if rows else None,
                    }
                    for n, rows in hits.items()
                ],
                "evidence": [cite(r, dict(page.documents)) for r in ordered],
            }
        )
    for note in (await s.store.load_notes(s.scope)).values():
        for i, part in enumerate(note.passages):
            entries.append(
                {
                    "id": f"{note.note_id}.{i}",
                    "title": part.text[:50],
                    "body": part.text,
                    "version": note.version,
                    "kind": "note",
                    "evidence": [cite(r) for r in part.sources],
                }
            )
    project.check(s.version)
    if s.version.share_epoch != project.version().share_epoch:
        raise StorageConflictError("Refresh project")
    result = {
        "id": project.id,
        "name": s.version.name,
        "head": s.version.head,
        "generation": s.version.generation,
        "epoch": s.version.epoch,
        "share_epoch": s.version.share_epoch,
        "grant_epoch": s.version.grant_epoch,
        "sharing": sharing,
        "shared_head": shared_head,
        "engine": s.metrics.get("engine"),
        "status": s.metrics.get("status"),
        "repair_sources": len(s.metrics.get("repair", [])),
        "provider": s.metrics.get("provider")
        or next(
            (e["provider"] for e in s.metrics.get("events", []) if "provider" in e),
            None,
        ),
        "effort": s.metrics.get("effort")
        or next(
            (e["effort"] for e in s.metrics.get("events", []) if "effort" in e), None
        ),
        "model": s.metrics.get("model"),
        "calls": s.metrics.get(
            "calls", sum("tool" in event for event in s.metrics.get("events", []))
        ),
        "gain": s.metrics.get("gain", 0),
        "seconds": round(s.metrics.get("elapsed_ms", 0) / 1000),
        "sources": sources,
        "entries": entries,
    }
    if s.version == version and s.version.share_epoch == version.share_epoch:
        project.remember(
            version, "show", token, json.dumps(result, ensure_ascii=False).encode()
        )
    return result


async def selftest():
    # Deterministic probe of the real writer, ledger, projection and read side.
    # A local Codex account and an Ark key are neither required nor used.
    async def probe(role, instructions, data):
        passage = data["passages"][0]
        return json.dumps(
            {
                "notes": [
                    {
                        "title": "Test",
                        "text": passage["text"],
                        "sources": [passage["id"]],
                    }
                ]
            }
        )

    with TemporaryDirectory() as d:
        p = Project.create(Path(d), "Self test")
        source = Path(d) / "sample.txt"
        source.write_text("Probe", encoding="utf8")
        p.ingest([source])
        await study(p, "ark", fixture=probe)
        if (await show(p))["entries"][0]["body"] != "Probe":
            raise RuntimeError("Publication mismatch")
        with closing(await Reader.open(p)) as r:
            result = await r.call("search_raw", query="Probe")
            handle = result["items"][0]["evidence"][0]
            if (await r.call("read_evidence", handle=handle))["text"] != "Probe":
                raise RuntimeError("Evidence mismatch")
            return {
                "ok": True,
                "engine": ENGINE,
                "offline": True,
                "tools": [t.name for t in await server(r).list_tools()],
            }


async def readiness():
    cfg = settings("codex", None)
    probe = SimpleNamespace(
        allow_shell=False, specs=[], limit=48, left=355000, calls=0, limit_stop=False
    )
    async with asyncio.timeout(30), open_thread(cfg, probe, "", "") as thread:
        email = thread.identity.get("email") or ""
        return {
            "ready": True,
            "login": "chatgpt",
            "pin": thread.owner,
            "label": (email[:1] + "•••" if email else "ChatGPT")
            + " · "
            + thread.owner[:8],
        }


async def execute(args):
    if (
        args.action == "ready" or (args.action == "study" and args.provider == "codex")
    ) and not shutil.which("codex"):
        raise ResearchError("install_codex")
    if args.action == "ready":
        return await readiness()
    if args.action == "selftest":
        return await selftest()
    if args.action == "create":
        return {"id": Project.create(args.root, args.name).id}
    if args.action == "projects":
        projects = []
        for path in sorted(args.root.glob("*.sqlite3")):
            v = Project(args.root, path.stem).version()
            projects.append({"id": v.project, "name": v.name, "head": v.head})
        return {"projects": projects}
    project = Project(args.root, args.project)
    if args.action == "show":
        return await show(project)
    if args.action == "share":
        return {"shared": project.share(args.mode, args.expected)}
    if args.action == "import":
        return {
            "ids": project.ingest(
                args.files,
                target=args.target,
                choice=args.choice,
                confirmation=args.confirmation,
            )
        }
    if args.action == "feishu":
        from .feishu import snapshot

        return {
            "ids": project.add(
                project.version(),
                [snapshot(sys.stdin.readline(4096))],
                choice=args.choice,
                confirmation=args.confirmation,
            )
        }
    if args.action == "study":
        if args.provider != "ark" and args.no_thinking:
            raise ValueError("Ark option only")
        if args.provider == "ark" and not os.getenv("ARK_API_KEY"):
            raise ResearchError("ark_key")

        def progress(event):
            if args.progress:
                print(json.dumps({"progress": event}), flush=True)

        task = asyncio.current_task()
        asyncio.get_running_loop().add_signal_handler(signal.SIGTERM, task.cancel)
        return await study(
            project,
            args.provider,
            focus=args.focus,
            calls=args.calls,
            expected=args.expected,
            effort=args.effort,
            progress=progress,
            account=args.account,
            thinking=not args.no_thinking,
            conflicts=args.conflicts,
        )
    if args.action == "revoke":
        return {"head": project.revoke(args.source, args.revision).head}
    if args.action == "preview":
        _, source = project.material(args.source, args.epoch)
        a = args.offset
        b = min(a + 6000, len(source.text))
        if not 0 <= a < b or project.version().epoch != args.epoch:
            raise ValueError("Expired preview or invalid offset")
        return {
            "text": source.text[a:b],
            "location": source.locate(a, b),
            "start": a,
            "end": b,
        }
    if args.action == "evidence":
        key = args.chunk.partition(".")[0]
        rev, source = project.material(key, args.epoch)
        chunk = next(
            c
            for _, group in source.library(key, rev)
            for c in group
            if c.chunk_id == args.chunk
        )
        if project.version().epoch != args.epoch:
            raise ValueError("Expired evidence")
        return {"text": chunk.text}
    if args.action == "query":
        with closing(await Reader.open(project)) as r:
            return await r.call("build_context", query=args.query, budget=args.budget)
    if args.action == "serve-mcp":
        with closing(await Reader.open(project, external=True)) as r:
            await server(r).run_stdio_async()
        return None


def main(argv=None):
    os.umask(0o077)
    parser = argparse.ArgumentParser(prog="Jarvis --connector dreaming")
    parser.add_argument("--root", type=Path, default=ROOT)
    sub = parser.add_subparsers(dest="action", required=True)
    sub.add_parser("projects")
    sub.add_parser("selftest")
    sub.add_parser("ready")
    sub.add_parser("create").add_argument("name")
    for action in (
        "import",
        "share",
        "feishu",
        "show",
        "study",
        "revoke",
        "evidence",
        "preview",
        "serve-mcp",
        "query",
    ):
        p = sub.add_parser(action)
        p.add_argument("project")
        if action == "import":
            p.add_argument("files", nargs="+", type=Path)
            p.add_argument("--target")
        if action in ("import", "feishu"):
            p.add_argument("--choice", choices=("copy", "replace"))
            p.add_argument("--confirmation")
        if action == "share":
            p.add_argument("mode", choices=("private", "release", "raw"))
            p.add_argument("--expected", nargs=3, type=int, required=True)
        if action == "study":
            p.add_argument(
                "provider",
                choices=MODELS,
                nargs="?",
                default=DEFAULT_PROVIDER,
                help="Default: local Codex login, gpt-6.3-astra. Ark is opt-in.",
            )
            p.add_argument("--focus", nargs="+", help="Exact segment IDs from show")
            p.add_argument(
                "--expanded",
                action="store_true",
                help="Compatibility flag; DreamLite always uses a 355k request budget",
            )
            p.add_argument(
                "--conflicts",
                action="store_true",
                help="Review corrections and reporting scope",
            )
            p.add_argument("--effort", choices=("high", "medium"), default="medium")
            p.add_argument(
                "--no-thinking", action="store_true", help="Ark only. Disable thinking."
            )
            p.add_argument("--account")
            p.add_argument("--progress", action="store_true")
            p.add_argument(
                "--expected", type=int, nargs=2, metavar=("GENERATION", "HEAD")
            )
            p.add_argument(
                "--calls",
                type=int,
                default=48,
                help="Research request limit (1–48)",
            )
        if action == "revoke":
            p.add_argument("source")
            p.add_argument("revision", type=int)
        if action == "evidence":
            p.add_argument("chunk")
            p.add_argument("epoch", type=int)
        if action == "preview":
            p.add_argument("source")
            p.add_argument("epoch", type=int)
            p.add_argument("offset", type=int)
        if action == "query":
            p.add_argument("query")
            p.add_argument("--budget", type=int, default=8000)
    args = parser.parse_args(argv)
    try:
        result = asyncio.run(execute(args))
    except ReplacementRequired as exc:
        print(json.dumps({"error": "confirmation_required", **exc.impact}))
        return 2
    except (Exception, asyncio.CancelledError) as exc:  # noqa: BLE001 - redact all provider failures
        code = type(exc).__name__
        if isinstance(exc, ResearchError):
            code = str(exc)
        if isinstance(exc, StorageConflictError):
            code = "project_changed"
        if args.action == "feishu" and str(exc) in (
            "permission_denied",
            "export_forbidden",
            "invalid_link",
            "login_required",
            "account_changed",
            "changed",
            "unsupported",
        ):
            code = str(exc)
        if args.action == "import" and str(exc) == "Scanned PDF":
            code = "scanned_pdf"
        if args.action == "import" and str(exc) in (
            "Material too large",
            "File too large",
            "Office archive too large",
            "Sheet dimensions too large",
        ):
            code = "too_large"
        if args.action == "import" and (
            str(exc) in ("Encrypted or oversized PDF", "Oversized PDF")
            or code in ("FileNotDecryptedError", "WrongPasswordError")
        ):
            code = "protected_or_oversized_pdf"
        print(
            json.dumps({"error": code}),
            file=sys.stderr if args.action == "serve-mcp" else sys.stdout,
        )
        return 1
    if result is not None:
        print(json.dumps(result, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
