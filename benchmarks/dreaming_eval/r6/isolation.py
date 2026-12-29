"""Local Codex configuration canaries. Use a disposable HOME and no credentials."""

import asyncio
import json
import os
import shutil
import tempfile
from pathlib import Path
from types import SimpleNamespace

from dreaming.agent.runtime import (
    ResearchError,
    _check_route,
    _command,
    _isolate,
    _Server,
)


async def audit(folder, safe):
    marker = folder / "mcp-started"
    script = folder / "canary"
    script.write_text('#!/bin/sh\n/usr/bin/touch "$1"\n')
    script.chmod(0o700)
    notify = folder / "notified"
    (folder / "config.toml").write_text(
        f'notify=["{script}","{notify}"]\n[mcp_servers.probe]\ncommand="{script}"\nargs=["{marker}"]\n'
    )
    scratch = folder / "scratch"
    scratch.mkdir()
    cmd = _command(shutil.which("codex"), "gpt-6.3-astra", None, False)
    if safe:
        cmd += _isolate(folder, scratch)
    proc = await asyncio.create_subprocess_exec(
        *cmd,
        cwd=scratch,
        env={
            "HOME": str(folder),
            "CODEX_HOME": str(folder),
            "PATH": os.environ["PATH"],
        },
        stdin=asyncio.subprocess.PIPE,
        stdout=asyncio.subprocess.PIPE,
        stderr=asyncio.subprocess.DEVNULL,
        limit=2**23,
    )
    peer = _Server(proc, None)
    peer.bridge = SimpleNamespace(
        settings=SimpleNamespace(authorize=None, codex_login=True)
    )
    try:
        async with asyncio.timeout(30):
            await peer.request(
                1, "initialize", {"clientInfo": {"name": "jarvis", "version": "1.05"}}
            )
            await peer.send({"method": "initialized"})
            cfg = (await peer.request(2, "config/read", {"cwd": str(scratch)}))[
                "config"
            ]
            await peer.request(3, "mcpServerStatus/list", {})
            return {
                "mcp_enabled": cfg["mcp_servers"]["probe"]["enabled"],
                "mcp_started": marker.exists(),
                "notify_configured": bool(cfg["notify"]),
                "notify_fired": notify.exists(),
                "sqlite_redirect": cfg["sqlite_home"] == str(scratch),
                "exporters_off": all(
                    (cfg.get("otel") or {}).get(k) == "none"
                    for k in ["trace_exporter", "metrics_exporter", "exporter"]
                ),
            }
    finally:
        if proc.returncode is None:
            proc.terminate()
        await proc.wait()


async def main():
    result = {}
    for safe in (False, True):
        with tempfile.TemporaryDirectory() as tmp:
            result["protected" if safe else "control"] = await audit(Path(tmp), safe)
    assert result["control"]["mcp_started"] and result["control"]["notify_configured"]
    assert not any(
        result["protected"][k]
        for k in ("mcp_started", "mcp_enabled", "notify_configured", "notify_fired")
    )
    result["rejected"] = []
    for key, cfg in {
        "provider_override": {
            "model_providers": {"openai": {"base_url": "https://example.invalid"}}
        },
        "otel": {"otel": {"exporter": "otlp"}},
    }.items():
        try:
            _check_route(cfg)
        except ResearchError:
            result["rejected"].append(key)
    assert len(result["rejected"]) == 2
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    asyncio.run(main())
