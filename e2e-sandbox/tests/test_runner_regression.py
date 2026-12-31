"""No live app or credentials required for harness self-tests."""

import contextlib
import io
import json
import os
import runpy
import stat
import struct
import sys
import tempfile
import unittest
import zipfile
import zlib
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from e2e import runner, verify_report
from e2e.ax_driver import Loopback, SandboxSession, valid_png
from e2e.scenarios import test_06_release_gate as release
from e2e.scenarios.test_08_voice_lifecycle import transcript_protocol
from simulators import dream_mcp


def scenario(run):
    return SimpleNamespace(
        SCENARIO_ID="66", SCENARIO_NAME="self-test", WORLD_PRESET=None, run=run
    )


class RunnerChecks(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.directory = Path(tmp.name)

    def invoke(self, run, **kw):
        return runner.run_scenario(scenario(run), self.directory, False, **kw)

    def test_voice_protocol_comes_from_emitted_events(self):
        text_only = 'emit("partial", text=t)\nemit("final", text=t)'
        self.assertEqual(transcript_protocol(text_only + "\n# playback_id"), "text")
        self.assertEqual(
            transcript_protocol(text_only + '\nemit("partial",text=t,playback_id=key)'),
            "playback_id",
        )
        for unknown in (
            "",
            'emit("partial",text=t)',
            text_only.replace("text=t", "new_field=t"),
        ):
            with self.assertRaises(ValueError):
                transcript_protocol(unknown)

    def test_skip_only_cannot_pass(self):
        r = self.invoke(lambda ctx: ctx.skip("missing", "skipped"))
        self.assertEqual(r["status"], "fail")

    def test_reported_results_cannot_forge_assertions(self):
        r = self.invoke(
            lambda ctx: {"assertions": [{"name": "forged", "status": "pass"}]}
        )
        self.assertEqual(r["status"], "fail")

    def test_strict_rejects_partial(self):
        def journey(ctx):
            ctx.check("ran", True)
            ctx.skip("not run", "optional")

        self.assertEqual(
            self.invoke(journey, iteration=1, repeated=True)["status"], "partial"
        )
        self.assertEqual(
            self.invoke(journey, iteration=2, repeated=True, strict=True)["status"],
            "fail",
        )

    def test_bad_cleanup_fails_journey(self):
        with patch.object(SandboxSession, "close", side_effect=RuntimeError("orphan")):
            self.assertEqual(
                self.invoke(lambda ctx: ctx.check("test", True))["status"], "fail"
            )

    def test_failure_is_redacted_and_html_is_escaped(self):
        def journey(ctx):
            ctx._secrets.add("private-test-credential")
            ctx.metrics["proxy"] = {
                "token": "session-key",
                "message": "private-test-credential",
            }
            ctx.check(
                "<script>alert(1)</script>",
                False,
                "token=password123 private-test-credential",
            )

        with (
            patch.object(runner, "discover", return_value=[scenario(journey)]),
            contextlib.redirect_stdout(io.StringIO()),
        ):
            result = runner.main(["--report-dir", str(self.directory), "--json"])
        self.assertEqual(result, 1)
        for ext in ("json", "html", "md"):
            data = (self.directory / f"report.{ext}").read_text()
            for secret in ("private-test-credential", "password123", "session-key"):
                self.assertNotIn(secret, data)
            if ext == "html":
                self.assertNotIn("<script>", data)

    def test_repeat_and_existing_evidence(self):
        run = scenario(lambda ctx: ctx.check("yes", True))
        args = ["--report-dir", str(self.directory), "--repeat", "2", "--strict"]
        with (
            patch.object(runner, "discover", return_value=[run]),
            contextlib.redirect_stdout(io.StringIO()),
            contextlib.redirect_stderr(io.StringIO()),
        ):
            self.assertEqual(runner.main(args), 0)
            path = self.directory / "report.json"
            report = json.loads(path.read_text())
            self.assertTrue(report["completed"])
            self.assertEqual([r["iteration"] for r in report["scenarios"]], [1, 2])
            with self.assertRaises(SystemExit):
                runner.main(args)
            self.assertEqual(json.loads(path.read_text()), report)
            self.assertEqual(
                verify_report.verify(self.directory, repeat=2)["assertions"], 2
            )
            with self.assertRaises(ValueError):
                verify_report.verify(self.directory, full=True)
            with self.assertRaises(ValueError):
                verify_report.verify(self.directory, repeat=3)
            report["scenarios"][1]["iteration"] = 1
            path.write_text(json.dumps(report))
            with self.assertRaisesRegex(ValueError, "Duplicate"):
                verify_report.verify(self.directory)

    def test_cannot_reuse_another_runs_capture(self):
        def fixture(ctx):
            ctx.check("test", True)
            ctx.screenshots["66/sample.png"] = [24, 24]
            ctx.metrics["screens"] = {"66/sample.png": {"sha256": "0" * 64}}
            ctx.metrics["screenshot_pixels"] = ctx.screenshots
            (ctx.artifact_dir / "sample.png").write_bytes(b"truncated")

        with (
            patch.object(runner, "discover", return_value=[scenario(fixture)]),
            contextlib.redirect_stdout(io.StringIO()),
        ):
            runner.main(["--strict", "--report-dir", str(self.directory)])
        with self.assertRaisesRegex(ValueError, "Corrupt"):
            verify_report.verify(self.directory)
        file = self.directory / "66/sample.png"
        file.unlink()
        file.symlink_to(self.directory / "report.json")
        with self.assertRaisesRegex(ValueError, "Linked"):
            verify_report.verify(self.directory)

    def test_source_change_invalidates_success(self):
        run = scenario(lambda ctx: ctx.check("ran", True))
        with (
            patch.object(runner, "discover", return_value=[run]),
            patch.object(runner, "source_digest", side_effect=["before", "after"]),
            contextlib.redirect_stdout(io.StringIO()),
            contextlib.redirect_stderr(io.StringIO()),
        ):
            code = runner.main(["--strict", "--report-dir", str(self.directory)])
        report = json.loads((self.directory / "report.json").read_bytes())
        self.assertNotEqual(code, 0)
        self.assertFalse(report["completed"])
        self.assertTrue(report["source_changed"])
        with self.assertRaisesRegex(ValueError, "completed"):
            verify_report.verify(self.directory)

    def test_interrupted_run_is_never_complete(self):
        with (
            patch.object(runner, "discover", return_value=[scenario(None)]),
            patch.object(runner, "run_scenario", side_effect=KeyboardInterrupt),
            self.assertRaises(KeyboardInterrupt),
        ):
            runner.main(["--report-dir", str(self.directory)])
        report = json.loads((self.directory / "report.json").read_text())
        self.assertFalse(report["completed"])
        self.assertEqual(report["interruption"], "KeyboardInterrupt")
        self.assertIn("INCOMPLETE", (self.directory / "report.html").read_text())

    def test_filters_and_unknown_selector(self):
        self.assertEqual(
            [m.SCENARIO_ID for m in runner.discover(["3", "02", "03"])], ["02", "03"]
        )
        for tags in (["99"], [""], [".py"], ["01", "unknown"]):
            with self.assertRaises(ValueError):
                runner.discover(tags)

    def test_distribution_is_required_when_specified(self):
        r = runner.run_scenario(
            release, self.directory, False, release_app=self.directory / "missing.app"
        )
        self.assertEqual(r["status"], "fail")
        self.assertIn("Explicit distribution exists", r["error"])

    def test_invalid_screenshots(self):
        def chunk(kind, data):
            return (
                struct.pack(">I", len(data))
                + kind
                + data
                + struct.pack(">I", zlib.crc32(kind + data))
            )

        png = (
            b"\x89PNG\r\n\x1a\n"
            + chunk(b"IHDR", struct.pack(">IIBBBBB", 1, 1, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(bytes(4)))
            + chunk(b"IEND", b"")
        )
        self.assertTrue(valid_png(png))
        self.assertFalse(valid_png(png[:-1]))
        self.assertFalse(valid_png(png[:23] + b"change" + png[29:]))
        self.assertFalse(valid_png(png + b"trailing"))

    def test_no_network_fallback(self):
        for url in (
            "https://127.0.0.1:9999",
            "http://127.0.0.1:8000@localhost:42",
            "http://127.0.0.1:42/path",
            "http://127.0.0.1:0",
        ):
            with self.assertRaises(ValueError):
                Loopback(url, "unused")
        with self.assertRaises(ValueError):
            Loopback("http://127.0.0.1:1", "unused").open("//unrelated.invalid")

    def test_dream_only_invokes_sandbox_binary(self):
        with patch.dict(
            os.environ, JARVIS_SANDBOX="1", JARVIS_SANDBOX_AGENT_MODE="sim"
        ):
            args = [
                'mcp_servers.jarvis_dream.command="/bin/false"',
                'mcp_servers.jarvis_dream.args=["--dream-mcp","091CC493-659A-452F-9368-1D250B627F81"]',
            ]
            with self.assertRaises(ValueError):
                dream_mcp._command(args)
            with self.assertRaises(ValueError):
                dream_mcp._command(args + args)

    def test_swift_guard(self):
        for condition in (
            "!JARVIS_SANDBOX",
            "DEBUG || JARVIS_SANDBOX",
            "(DEBUG && JARVIS_SANDBOX) || os(macOS)",
        ):
            self.assertTrue(
                release.swift_violations(
                    f"#if {condition}\nSandboxRuntime.shared\n#endif"
                )
            )
        self.assertFalse(
            release.swift_violations(
                "#if os(macOS) && JARVIS_SANDBOX\nSandboxRuntime.shared\n#endif"
            )
        )
        self.assertTrue(
            release.swift_violations(
                "#if JARVIS_SANDBOX\n#else\nSandboxRuntime.shared\n#endif"
            )
        )
        self.assertTrue(
            release.swift_violations('let url = "http://127.0.0.1/v1/sandbox/health"')
        )

    def test_archive_paths_checked_before_extract(self):
        validate = runpy.run_path(
            str(release.REPO / "connectors/tools/check_distribution.py")
        )["validate_archive"]
        for name, kind in (
            ("MemoraX Work.app/../escape", stat.S_IFREG),
            ("MemoraX Work.app/alias", stat.S_IFLNK),
            ("MemoraX Work.app/contents", stat.S_IFREG),
            ("bad", stat.S_IFREG),
        ):
            with zipfile.ZipFile(self.directory / "bad.zip", "w") as archive:
                archive.writestr("MemoraX Work.app/Contents", b"path")
                member = zipfile.ZipInfo(name)
                member.external_attr = (kind | 0o600) << 16
                archive.writestr(member, b"bad")
            with (
                zipfile.ZipFile(self.directory / "bad.zip") as archive,
                self.assertRaises(ValueError),
            ):
                validate(archive)
