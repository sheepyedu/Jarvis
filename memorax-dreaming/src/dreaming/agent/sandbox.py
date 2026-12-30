"""Verify isolation locally, or run Bash in an explicitly configured disposable container."""

import asyncio
import os
import shutil
import sys
import tempfile
from pathlib import Path

from .specs import S, tool

PATH = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
SHELL = tool(
    "library_shell",
    "Run a Bash command from the read-only library root. Use grep, rg, awk, sed and python3 "
    "freely. No network, 45 seconds, 24000 bytes of output. Commands are independent.",
    {"command": S},
    ["command"],
)


def profile():
    files = '":minimal" = "read", ":workspace_roots" = "read"'
    if sys.platform == "darwin":
        files += ', "/opt/homebrew/bin/rg" = "read", "/opt/homebrew/Cellar/ripgrep" = "read", "/Library/Developer/CommandLineTools" = "read"'
    return [
        "-c",
        "permissions.research.filesystem={" + files + "}",
        "-c",
        "permissions.research.network.enabled=false",
    ]


async def _run(args, cwd, data=None, env=None):
    proc = await asyncio.create_subprocess_exec(
        *args,
        cwd=cwd,
        env=env,
        stdin=asyncio.subprocess.PIPE if data else asyncio.subprocess.DEVNULL,
        stdout=asyncio.subprocess.PIPE,
        stderr=asyncio.subprocess.STDOUT,
    )
    try:
        result, _ = await asyncio.wait_for(proc.communicate(data), 60)
        return proc.returncode, result.decode(errors="replace")
    finally:
        if proc.returncode is None:
            proc.kill()
            await proc.wait()


async def container_shell(image, cwd, command):
    # The image is operator-selected. Only the disposable document directory
    # is visible. The command is stdin data and cannot supply Docker flags.
    if image.startswith("-") or "," in str(cwd):
        raise ValueError("Invalid shell image or directory")
    args = [
        "docker",
        "run",
        "--rm",
        "-i",
        "--pull=never",
        "--network=none",
        "--read-only",
        "--cap-drop=ALL",
        "--security-opt=no-new-privileges",
        "--user=65534:65534",
        "--memory=512m",
        "--pids-limit=64",
        "--cpus=1",
        "--log-driver=none",
        "--mount",
        f"type=bind,src={cwd},dst=/library,readonly",
        "--workdir=/library",
        "--entrypoint=/usr/bin/timeout",
        image,
        "-k",
        "2",
        "45",
        "/bin/bash",
        "--noprofile",
        "--norc",
        "-c",
        "set -o pipefail; /bin/bash --noprofile --norc -s 2>&1 | head -c 24000",
    ]
    status, text = await _run(args, cwd, command.encode())
    if status == 125:
        raise RuntimeError("Codex Wiki shell container unavailable")
    return status, text


async def check_sandbox(image=None, *, shell=True):
    binary = shutil.which("codex")
    if not binary:
        raise RuntimeError("Codex Dreaming requires codex on PATH")
    if not shell:
        return binary
    if not shutil.which("rg"):
        raise RuntimeError("Codex Dreaming requires codex and rg on PATH")
    with tempfile.TemporaryDirectory(prefix="mx-dream-check-") as home:
        cwd = Path(home).resolve() / "documents"
        cwd.mkdir()
        (cwd / "sample.txt").write_text("MemoraX", encoding="utf-8")
        probe = (
            "rg -q MemoraX sample.txt && python3 -B -c 'import json, re' "
            "&& ! touch unexpected && ! (echo changed > sample.txt) && echo READ_ONLY_OK"
        )
        if image:
            status, result = await container_shell(image, cwd, probe)
        else:
            status, result = await _run(
                [
                    binary,
                    "sandbox",
                    *profile(),
                    "-P",
                    "research",
                    "--",
                    "/bin/bash",
                    "--noprofile",
                    "--norc",
                    "-c",
                    probe,
                ],
                cwd,
                env={"PATH": PATH, "HOME": home, "CODEX_HOME": home, "LANG": "C.UTF-8"},
            )
        if (cwd / "unexpected").exists() or (cwd / "sample.txt").read_bytes() != b"MemoraX":
            raise RuntimeError("Codex shell unexpectedly has write access to the research library")
        if status or "READ_ONLY_OK" not in result:
            raise RuntimeError(
                "Codex read-only sandbox check failed. Check Bash, rg, Python 3 and "
                "sandbox support (including user namespaces for bubblewrap on Linux)."
            )
    return binary


def main():
    asyncio.run(check_sandbox(os.getenv("DREAMING_CODEX_SHELL_IMAGE")))
    print("Codex read-only sandbox OK")


if __name__ == "__main__":
    main()
