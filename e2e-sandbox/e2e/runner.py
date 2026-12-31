"""Run isolated GUI journeys. Examples: runner.py 01 04 --json, runner.py release."""

import argparse
import fcntl
import hashlib
import importlib
import json
import os
import signal
import subprocess
import sys
import time
import traceback
from contextlib import contextmanager
from datetime import datetime
from html import escape
from pathlib import Path

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from e2e.ax_driver import APP, ROOT, SandboxSession
from simulators import private_write


def discover(filters):
    scenarios = []
    filters = list(filters)
    if filters == ["all"]:
        filters = []
    if any(not f.strip().removesuffix(".py") for f in filters):
        raise ValueError("Empty scenario selector")
    matches = set()
    ids = set()
    for file in sorted(
        Path(__file__).with_name("scenarios").glob("test_[0-9][0-9]_*.py")
    ):
        module = importlib.import_module(f"e2e.scenarios.{file.stem}")
        if module.SCENARIO_ID != file.name[5:7] or module.SCENARIO_ID in ids:
            raise ValueError(f"Duplicate or mismatched scenario number in {file.name}")
        ids.add(module.SCENARIO_ID)
        tags = (file.stem, module.SCENARIO_NAME.casefold(), module.WORLD_PRESET or "")
        found = {
            query
            for query in filters
            if (
                query.zfill(2) == module.SCENARIO_ID
                if query.isdigit()
                else any(query.casefold().removesuffix(".py") in tag for tag in tags)
            )
        }
        if not filters or found:
            scenarios.append(module)
            matches.update(found)
    if set(filters) - matches:
        raise ValueError(
            "Unmatched scenario filters: " + ", ".join(sorted(set(filters) - matches))
        )
    if not scenarios:
        raise ValueError("No E2E scenarios found")
    return scenarios


def run_scenario(
    module,
    report_dir,
    keep_world,
    *,
    strict=False,
    release_app=None,
    iteration=1,
    repeated=False,
):
    start = time.monotonic()
    sid = module.SCENARIO_ID
    name = f"{sid}-{iteration:02d}" if repeated else sid
    target = report_dir / name
    if target.exists() or target.is_symlink():
        raise FileExistsError(f"Refusing to reuse an evidence directory: {name}")
    ctx = SandboxSession(module.WORLD_PRESET, target, keep_world=keep_world)
    ctx.release_app = release_app
    ctx.prepare_world = getattr(module, "prepare_world", None)
    result = {
        "id": sid,
        "iteration": iteration,
        "name": module.SCENARIO_NAME,
        "world_preset": module.WORLD_PRESET,
        "status": "fail",
        "error": None,
        "traceback": None,
    }
    try:
        with ctx:
            initial = len(ctx.assertions)
            module.run(ctx)
            # Neither startup checks nor assertions in a return value prove the journey ran.
            checks = ctx.assertions
            if not any(a["status"] == "pass" for a in checks[initial:]):
                raise AssertionError("Scenario performed no successful checks")
            if any(a["status"] not in ("pass", "skip") for a in checks):
                raise AssertionError("Required assertions failed")
            skipped = any(a["status"] == "skip" for a in checks)
            if strict and skipped:
                raise AssertionError("Strict mode requires zero skipped checks")
        result["status"] = "partial" if skipped else "pass"
    except Exception as exc:  # noqa: BLE001 - report a failed journey and continue the suite
        message = ctx.redact(str(exc)) or type(exc).__name__
        result.update(error=message, traceback=ctx.redact(traceback.format_exc()))
        if not ctx.assertions or ctx.assertions[-1]["status"] != "fail":
            ctx.assertions.append(
                {"name": type(exc).__name__, "status": "fail", "detail": message}
            )
    result.update(ctx.result())

    # Never echo an active control credential in a traceback, nested diagnostic
    # payload or human-readable report, even when --keep-world is in use.
    def scrub(value):
        if isinstance(value, dict):
            return {
                str(key): (
                    "[redacted]"
                    if str(key).casefold()
                    in {"token", "password", "authorization", "secret", "api_key"}
                    else scrub(v)
                )
                for key, v in value.items()
            }
        if isinstance(value, (tuple, list)):
            return [scrub(v) for v in value]
        return ctx.redact(value) if isinstance(value, str) else value

    result = scrub(result)
    result["duration_seconds"] = round(time.monotonic() - start, 3)
    return result


@contextmanager
def prepared_app(required):
    if not required:
        yield None
        return
    script = ROOT / "app/build_sandbox_app.sh"
    subprocess.run(["/bin/bash", script], cwd=ROOT, check=True, stdout=sys.stderr)
    with (ROOT / ".build/build.lock").open("r") as lock:
        fcntl.flock(lock, fcntl.LOCK_SH)
        stamp = (ROOT / ".build/build.sha256").read_text().split()
        if len(stamp) != 2 or APP.resolve() != APP or not APP.is_file():
            raise RuntimeError("Invalid sandbox build")
        yield {
            "compiler": stamp[0],
            "package": stamp[1],
            "binary_sha256": hashlib.sha256(APP.read_bytes()).hexdigest(),
        }


def markdown(report):
    summary = report["summary"]
    lines = [
        "# Jarvis Sandbox · E2E",
        "",
        report["started_at"],
        "",
        (
            f"**{summary['passed']} passed · {summary['partial']} partial · {summary['failed']} failed** "
            f"· {summary['skipped_checks']} skipped checks · {summary['duration_seconds']:.2f} s"
        ),
        "",
    ]
    if not report["completed"]:
        lines.append(
            "**INCOMPLETE** · " + str(report.get("interruption", "In progress"))
        )
    for item in report["scenarios"]:
        lines += [
            f"## {item['id']} / {item['iteration']} · {item['name']} — {item['status'].upper()}",
            "",
            f"World `{item['world_preset'] or 'static'}` · {item['duration_seconds']:.2f} s",
            "",
        ]
        for step in item["assertions"]:
            detail = f" — {step['detail']}" if step.get("detail") else ""
            lines.append(f"- **{step['status'].upper()}** {step['name']}{detail}")
        if item["metrics"]:
            lines += [
                "",
                "```json",
                json.dumps(item["metrics"], indent=2, ensure_ascii=False),
                "```",
            ]
        if item["traceback"]:
            lines += ["", "```text", item["traceback"].replace("```", "'''"), "```"]
        for path in item["screenshots"]:
            lines += ["", f"[![{Path(path).stem} · 2×]({path})]({path})"]
        lines.append("")
    return "\n".join(lines)


CSS = """
:root{color-scheme:dark;font:16px/1.55 -apple-system,BlinkMacSystemFont,sans-serif;
background:#10131b;color:#ebedf6}body{margin:3rem auto;padding:0 5vw;max-width:1050px}
h1,h2,p{margin:0 0 .55rem}h1{font-size:clamp(1.9rem,5vw,3.4rem);letter-spacing:-.04em}
h2{font-size:1.24rem}header{margin-bottom:2.25rem}small,time,figcaption{color:#a8b4c9}
section{background:#191f2a;border:1px solid #323e51;border-radius:16px;padding:1.4rem;margin:1.2rem 0}
.pass{color:#72e0ba}.fail{color:#ff958c}.partial,.skip{color:#f6c57a}b{margin-right:.6em}
ul{padding:0;list-style:none}li{padding:.45em 0;border-top:1px solid #2b3546;overflow-wrap:anywhere}
summary{cursor:pointer}pre{background:#0e131e;white-space:pre-wrap;overflow-wrap:anywhere;
padding:1rem;border-radius:8px}aside{display:grid;gap:1rem;grid-template-columns:repeat(auto-fit,minmax(min(100%,290px),1fr))}
figure{margin:1rem 0 0}img{width:100%;border-radius:8px}figcaption{font-size:.9rem}
"""


def html(report):
    s = report["summary"]
    parts = [
        "<!doctype html><html lang=en><meta charset=utf-8>",
        '<meta name="viewport" content="width=device-width,initial-scale=1">',
        f"<title>Jarvis Sandbox · E2E</title><style>{CSS}</style><body>",
        f"<header><time>{escape(report['started_at'])}</time><h1>Jarvis Sandbox · E2E</h1>",
        (
            f"<b class=pass>{s['passed']} passed</b><b class=fail>{s['failed']} failed</b>"
            f"<b class=partial>{s['partial']} partial</b><b class=skip>{s['skipped_checks']} skipped checks</b>"
            f"<small>{s['duration_seconds']:.2f} s</small></header>"
        ),
    ]
    if not report["completed"]:
        parts.append(
            '<strong class="fail">INCOMPLETE · '
            + escape(report.get("interruption", "In progress"))
            + "</strong>"
        )
    if report.get("build"):
        parts.append(
            "<small>Sandbox SHA-256 · "
            + escape(report["build"]["binary_sha256"])
            + "</small>"
        )
    for item in report["scenarios"]:
        status = item["status"]
        parts += [
            (
                f'<section><h2><b class="{status}">{status.upper()}</b>'
                f"{escape(item['id'])} / {item['iteration']} · {escape(item['name'])}</h2>"
            ),
            (
                f"<small>{escape(item['world_preset'] or 'static')} · "
                f"{item['duration_seconds']:.2f} s</small><ul>"
            ),
        ]
        for step in item["assertions"]:
            status = step["status"]
            detail = " — " + escape(step["detail"]) if step.get("detail") else ""
            parts.append(
                f'<li><b class="{status}">{status.upper()}</b>{escape(step["name"])}{detail}</li>'
            )
        parts.append("</ul>")
        if item["metrics"]:
            metrics = escape(json.dumps(item["metrics"], ensure_ascii=False, indent=2))
            parts.append(
                f"<details><summary>Metrics</summary><pre>{metrics}</pre></details>"
            )
        if item["traceback"]:
            parts.append(f'<pre class="fail">{escape(item["traceback"])}</pre>')
        parts.append("<aside>")
        for path in item["screenshots"]:
            url, title = escape(path), escape(Path(path).stem)
            parts.append(
                f'<figure><a href="{url}"><img src="{url}" loading="lazy" alt="{title}"></a>'
                f"<figcaption>{title} · 2× Retina</figcaption></figure>"
            )
        parts.append("</aside></section>")
    return "".join(parts) + "</body></html>\n"


def write_reports(directory, report):
    payload = json.dumps(report, indent=2, ensure_ascii=False)
    for extension, contents in (
        ("json", payload + "\n"),
        ("md", markdown(report)),
        ("html", html(report)),
    ):
        private_write(directory / f"report.{extension}", contents)
    return payload


def source_digest():
    # A concurrent edit can otherwise make a passing report refer to a
    # different source revision from the sandbox process it exercised.
    repo = ROOT.parent
    files = [
        *(repo / "macOS/Jarvis").glob("*.swift"),
        ROOT / "app/SandboxOverlay.swift",
        ROOT / "app/build_sandbox_app.sh",
        repo / "macOS/Tools/project.py",
        repo / "connectors/tools/check_distribution.py",
        ROOT / "sandbox",
    ]
    for section in ("e2e", "simulators", "worlds"):
        files.extend((ROOT / section).rglob("*.py"))
    files.extend((ROOT / "simulators").glob("*.sb"))
    digest = hashlib.sha256()
    for file in sorted(files):
        digest.update(str(file.relative_to(repo)).encode() + b"\0")
        digest.update(hashlib.sha256(file.read_bytes()).digest())
    return digest.hexdigest()


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "scenario_filter", nargs="*", help="Scenario number, name, filename or preset"
    )
    parser.add_argument("--report-dir", type=Path)
    parser.add_argument("--keep-world", action="store_true")
    parser.add_argument(
        "--json", action="store_true", help="Print the JSON report on stdout"
    )
    parser.add_argument(
        "--strict", action="store_true", help="Fail on any skipped check"
    )
    parser.add_argument(
        "--repeat",
        type=int,
        default=1,
        help="Run each journey in a new world each time",
    )
    parser.add_argument(
        "--release-app",
        type=Path,
        help="Path to the actual Release MemoraX Work.app or distribution ZIP",
    )
    options = parser.parse_args(argv)
    if options.repeat < 1:
        parser.error("--repeat must be positive")
    try:
        selected = discover(options.scenario_filter)
    except ValueError as exc:
        parser.error(str(exc))
    if options.release_app and not any(m.SCENARIO_ID == "06" for m in selected):
        parser.error("--release-app needs scenario 06")
    now = datetime.now().astimezone()
    started = time.monotonic()
    raw_dir = options.report_dir or ROOT / "reports" / now.strftime("%Y%m%d-%H%M%S-%f")
    if raw_dir.is_symlink():
        parser.error("A report directory must not be a symlink")
    directory = raw_dir.resolve()
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    if any(directory.iterdir()):
        parser.error("Use a new or empty report directory to preserve earlier evidence")
    results = []
    report = {
        "started_at": now.isoformat(timespec="seconds"),
        "report_dir": str(directory),
        "temporary": options.report_dir is None,
        "strict": options.strict,
        "scenarios": results,
        "expected": len(selected) * options.repeat,
        "completed": False,
    }

    def save():
        def n(status):
            return sum(r["status"] == status for r in results)

        report["summary"] = {
            "total": len(results),
            "passed": n("pass"),
            "partial": n("partial"),
            "failed": n("fail"),
            "skipped_checks": sum(
                a["status"] == "skip" for r in results for a in r["assertions"]
            ),
            "duration_seconds": round(time.monotonic() - started, 3),
        }
        return write_reports(directory, report)

    save()
    try:
        report["source_sha256"] = source_digest()
        with prepared_app(any(m.WORLD_PRESET for m in selected)) as build:
            report["build"] = build
            for iteration in range(1, options.repeat + 1):
                for scenario in selected:
                    if not options.json:
                        print(
                            f"Running {scenario.SCENARIO_ID} · {scenario.SCENARIO_NAME} ({iteration}/{options.repeat})",
                            flush=True,
                        )
                    item = run_scenario(
                        scenario,
                        directory,
                        options.keep_world,
                        strict=options.strict,
                        release_app=options.release_app,
                        iteration=iteration,
                        repeated=options.repeat > 1,
                    )
                    results.append(item)
                    if source_digest() != report["source_sha256"]:
                        report["source_changed"] = True
                        raise RuntimeError(
                            "Source changed during E2E. Rebuild and rerun this selection."
                        )
                    if not options.json:
                        print(
                            f"  {item['status'].upper()} · {item['duration_seconds']:.2f} s",
                            flush=True,
                        )
                        if item["error"]:
                            print(item["error"], file=sys.stderr)
                    save()
        report["completed"] = True
    except BaseException as exc:
        report["interruption"] = (
            "Source changed during E2E"
            if report.get("source_changed")
            else type(exc).__name__
        )
        if isinstance(exc, (SystemExit, KeyboardInterrupt)):
            raise
        print(str(exc), file=sys.stderr)
    finally:
        payload = save()
    print(payload if options.json else f"Report: {directory / 'report.html'}")
    return int(not report["completed"] or bool(report["summary"]["failed"]))


if __name__ == "__main__":

    def terminate(signum, frame):
        raise SystemExit(128 + signum)

    os.umask(0o077)
    signal.signal(signal.SIGTERM, terminate)
    sys.exit(main())
