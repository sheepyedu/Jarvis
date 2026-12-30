"""Run with DREAMLITE_TEST_CODEX=1. Never accesses the real configuration or account."""

import asyncio
import json
import os
import shutil
from pathlib import Path

import judge_wire
import pytest
from dreamlite import astra

pytestmark = pytest.mark.skipif(
    os.getenv("DREAMLITE_TEST_CODEX") != "1" or not shutil.which("codex"),
    reason="opt-in isolated CLI probe",
)


async def probe(module, home, wd):
    args, env = (
        module.launch(str(wd), "medium") if module is astra else module.launch(str(wd))
    )
    assert Path(env["CODEX_HOME"]) == home.resolve()
    assert not any(
        k in env for k in ("ARK_API_KEY", "OPENAI_API_KEY", "OPENAI_BASE_URL")
    )
    proc = await asyncio.create_subprocess_exec(
        *args, env=env, cwd=wd, stdin=-1, stdout=-1, stderr=-3, limit=1 << 22
    )

    async def rpc(i, method, params):
        data = {"method": method, "params": params}
        if i:
            data["id"] = i
        proc.stdin.write((json.dumps(data) + "\n").encode())
        await proc.stdin.drain()
        while i:
            frame = json.loads(await proc.stdout.readline())
            if frame.get("id") == i:
                return frame["result"]

    try:
        async with asyncio.timeout(30):
            await rpc(
                1, "initialize", {"clientInfo": {"name": "probe", "version": "1.0"}}
            )
            await rpc(None, "initialized", {})
            cfg = (await rpc(2, "config/read", {"cwd": str(wd)}))["config"]
            await rpc(3, "mcpServerStatus/list", {})
            module.check(cfg)
            assert not cfg["mcp_servers"]["test"]["enabled"] and not cfg["notify"]
            assert all(
                (cfg.get("otel") or {}).get(k) == "none"
                for k in ("exporter", "trace_exporter", "metrics_exporter")
            )
            assert not (home / "marker").exists()
    finally:
        if proc.returncode is None:
            proc.terminate()
        await proc.wait()


@pytest.mark.parametrize("module", [astra, judge_wire])
def test_session_lockdown(tmp_path, monkeypatch, module):
    wd = tmp_path / "cwd"
    wd.mkdir()
    monkeypatch.setenv("HOME", str(tmp_path))
    monkeypatch.setenv("CODEX_HOME", str(tmp_path))
    (tmp_path / "config.toml").write_text(
        f'notify=["/usr/bin/touch","{tmp_path}/marker"]\n[mcp_servers.test]\ncommand="/usr/bin/touch"\nargs=["{tmp_path}/marker"]\n'
    )
    asyncio.run(probe(module, tmp_path, wd))
