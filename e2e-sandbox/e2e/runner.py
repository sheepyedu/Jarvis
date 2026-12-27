"""Run isolated GUI journeys. Examples: runner.py 01 04 --json, runner.py release."""

import argparse
import importlib
import json
import signal
import sys
import time
import traceback
from datetime import datetime
from html import escape
from pathlib import Path

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from e2e.ax_driver import ROOT, SandboxSession


def discover(filters):
    scenarios = []
    matches = set()
    for file in sorted(Path(__file__).with_name("scenarios").glob("test_[0-9][0-9]_*.py")):
        module = importlib.import_module(f"e2e.scenarios.{file.stem}")
        tags = (file.stem, module.SCENARIO_NAME.casefold(), module.WORLD_PRESET or "")
        found = {
            query for query in filters if any(query.casefold().removesuffix(".py") in tag for tag in tags)
        }
        if not filters or found:
            scenarios.append(module)
            matches.update(found)
    if set(filters) - matches:
        raise ValueError("Unmatched scenario filters: " + ", ".join(sorted(set(filters) - matches)))
    if not scenarios:
        raise ValueError("No E2E scenarios found")
    return scenarios


def run_scenario(module, report_dir, keep_world):
    start = time.monotonic()
    sid = module.SCENARIO_ID
    ctx = SandboxSession(module.WORLD_PRESET, report_dir / sid, keep_world=keep_world)
    result = {
        "id": sid,
        "name": module.SCENARIO_NAME,
        "world_preset": module.WORLD_PRESET,
        "status": "fail",
        "error": None,
        "traceback": None,
    }
    try:
        with ctx:
            steps = module.run(ctx)
            if not steps["assertions"] or any(a["status"] == "fail" for a in steps["assertions"]):
                raise AssertionError("Scenario did not complete all required assertions")
        result.update(steps, status="pass")
    except Exception as exc:  # noqa: BLE001 - report every failed journey and continue the suite
        result.update(ctx.result(), error=str(exc), traceback=traceback.format_exc())
        if not ctx.assertions or ctx.assertions[-1]["status"] != "fail":
            ctx.assertions.append({"name": type(exc).__name__, "status": "fail", "detail": str(exc)})
    result["duration_seconds"] = round(time.monotonic() - start, 3)
    return result


def markdown(report):
    summary = report["summary"]
    lines = [
        "# Jarvis Sandbox · E2E",
        "",
        report["started_at"],
        "",
        (
            f"**{summary['passed']} passed · {summary['failed']} failed** "
            f"· {summary['skipped_checks']} skipped checks · {summary['duration_seconds']:.2f} s"
        ),
        "",
    ]
    for item in report["scenarios"]:
        lines += [
            f"## {item['id']} · {item['name']} — {item['status'].upper()}",
            "",
            f"World `{item['world_preset'] or 'static'}` · {item['duration_seconds']:.2f} s",
            "",
        ]
        for step in item["assertions"]:
            detail = f" — {step['detail']}" if step.get("detail") else ""
            lines.append(f"- **{step['status'].upper()}** {step['name']}{detail}")
        if item["metrics"]:
            lines += ["", "```json", json.dumps(item["metrics"], indent=2, ensure_ascii=False), "```"]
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
.pass{color:#72e0ba}.fail{color:#ff958c}.skip{color:#f6c57a}b{margin-right:.6em}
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
            f"<b class=skip>{s['skipped_checks']} skipped checks</b>"
            f"<small>{s['duration_seconds']:.2f} s</small></header>"
        ),
    ]
    for item in report["scenarios"]:
        status = item["status"]
        parts += [
            (
                f'<section><h2><b class="{status}">{status.upper()}</b>'
                f"{escape(item['id'])} · {escape(item['name'])}</h2>"
            ),
            (
                f"<small>{escape(item['world_preset'] or 'static')} · "
                f"{item['duration_seconds']:.2f} s</small><ul>"
            ),
        ]
        for step in item["assertions"]:
            status = step["status"]
            detail = " — " + escape(step["detail"]) if step.get("detail") else ""
            parts.append(f'<li><b class="{status}">{status.upper()}</b>{escape(step["name"])}{detail}</li>')
        parts.append("</ul>")
        if item["metrics"]:
            metrics = escape(json.dumps(item["metrics"], ensure_ascii=False, indent=2))
            parts.append(f"<details><summary>Metrics</summary><pre>{metrics}</pre></details>")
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
    for extension, contents in (("json", payload + "\n"), ("md", markdown(report)), ("html", html(report))):
        (directory / f"report.{extension}").write_text(contents, encoding="utf-8")
    return payload


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("scenario_filter", nargs="*", help="Scenario number, name, filename or preset")
    parser.add_argument("--report-dir", type=Path)
    parser.add_argument("--keep-world", action="store_true")
    parser.add_argument("--json", action="store_true", help="Print the JSON report on stdout")
    options = parser.parse_args(argv)
    try:
        selected = discover(options.scenario_filter)
    except ValueError as exc:
        parser.error(str(exc))
    now = datetime.now().astimezone()
    started = time.monotonic()
    directory = (options.report_dir or ROOT / "reports" / now.strftime("%Y%m%d-%H%M%S-%f")).resolve()
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    results = []
    report = {
        "started_at": now.isoformat(timespec="seconds"),
        "report_dir": str(directory),
        "scenarios": results,
    }
    for scenario in selected:
        if not options.json:
            print(f"Running {scenario.SCENARIO_ID} · {scenario.SCENARIO_NAME}", flush=True)
        item = run_scenario(scenario, directory, options.keep_world)
        results.append(item)
        if not options.json:
            print(f"  {item['status'].upper()} · {item['duration_seconds']:.2f} s", flush=True)
            if item["error"]:
                print(item["error"], file=sys.stderr)
        failed = sum(r["status"] == "fail" for r in results)
        report["summary"] = {
            "total": len(results),
            "passed": len(results) - failed,
            "failed": failed,
            "skipped_checks": sum(a["status"] == "skip" for r in results for a in r["assertions"]),
            "duration_seconds": round(time.monotonic() - started, 3),
        }
        payload = write_reports(directory, report)
    print(payload if options.json else f"Report: {directory / 'report.html'}")
    return int(failed != 0)


if __name__ == "__main__":

    def terminate(signum, frame):
        raise SystemExit(128 + signum)

    signal.signal(signal.SIGTERM, terminate)
    sys.exit(main())
