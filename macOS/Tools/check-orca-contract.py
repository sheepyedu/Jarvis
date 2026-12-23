"""Local version/command audit. Never invokes an operation or queries any sessions."""

import json
import re
import subprocess
import sys
from pathlib import Path

exe = Path(sys.argv[1]).resolve()
orca = Path(sys.argv[2]).resolve()


def invoke(*args):
    return subprocess.check_output(args, timeout=10, text=True)


contract = json.loads(invoke(exe, "--jarvis-id", "capabilities"))
assert contract["memory"] is False
print("Installed Orca", invoke(orca, "--version").strip())
assert set(contract["orca_contract"]["bot"]) == {"list", "chats"}
for verb in ("list", "chats"):
    assert "Usage:" in invoke(orca, "bot", verb, "--help")
print("PASS bot discovery contract")
for group in ("agent", "orchestration"):
    content = invoke(orca, group, "--help")
    names = set(
        re.findall(
            r"^  ([a-z-]+(?: (?:prepare-codex|off|on|status)\b)?) +",
            content,
            re.MULTILINE,
        )
    )
    declared = set(contract["orca_contract"][group])
    assert names.issubset(declared), (group, "new commands", names - declared)
    for name in sorted(declared):
        help_text = invoke(orca, group, *name.split(), "--help")
        assert "Usage:" in help_text and name in help_text, (group, name)
    print("PASS", group, len(declared), "help contracts, runtime behavior untested")
if not contract["orca_enabled"]:
    p = subprocess.run(
        [exe, "--jarvis-id", "orca", "agent", "list"],
        capture_output=True,
        text=True,
        timeout=10,
        check=False,
    )
    assert p.returncode == 77 and json.loads(p.stdout)["error"] == "orca_disconnected"
    print("PASS disconnected Jarvis refused discovery")
print("PASS executable self-check", invoke(exe, "--jarvis-id", "self-check").strip())
