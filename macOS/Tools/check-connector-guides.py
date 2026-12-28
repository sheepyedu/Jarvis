"""Check bundled Markdown and the CLI grammar, intercepting argparse before any action."""

import argparse
import json
import re
import shlex
import subprocess
import sys
import tempfile
import tomllib
import zipfile
from importlib.metadata import EntryPoint
from pathlib import Path
from unittest.mock import patch

mac = Path(__file__).resolve().parents[1]
sources = mac.parent / "connectors"
sys.path.insert(0, str(sources))
sys.path.insert(0, str(mac))
from Tools.connector_human import PAGES, render
from oddot_connectors.cli import run
from oddot_connectors.feishu.transport import SCOPES as FEISHU_SCOPES
from oddot_connectors.oddot import NAME, SOURCES
from oddot_connectors.zoom.oauth import ALLOWED as ZOOM_SCOPES


class Parsed(BaseException):
    pass


original = argparse.ArgumentParser.parse_args


def verify(self, *args, **kwargs):
    raise Parsed(original(self, *args, **kwargs))


scripts = tomllib.loads((sources / "pyproject.toml").read_text())["project"]["scripts"]
entrypoints = {
    name: EntryPoint(name=name, value=target, group="console_scripts").load()
    for name, target in scripts.items()
    if name.startswith("oddot-") and target.startswith("oddot_connectors.")
}


def check_argv(argv, path):
    # Use the entry point declared by the project, never a binary or shell command
    # from a guide. Abort immediately after argparse and before any connector work.
    program = argv[0]
    assert program in entrypoints, (path, "unknown CLI alias", program)
    try:
        with patch.object(sys, "argv", list(argv)):
            entrypoints[program]()
    except Parsed as done:
        return vars(done.args[0])
    except SystemExit as exc:
        raise AssertionError((path, "invalid CLI example", argv)) from exc
    raise AssertionError((path, "parser not reached", argv))


hub = (mac / "Oddot/ConnectorHub.swift").read_text()
catalog = hub.split("static let catalog:")[1].split("enum ConnectorBridge")[0]
known = set(re.findall(r'\.init\(\s*"([a-z-]+)"', catalog))
assert "managedSources = Set(catalog.map(" in hub
assert set(SOURCES) <= known
assert re.search(r'static let syncSettings\s*=\s*ConnectorInfo\(\s*"oddot"', hub)
descriptor = run(argparse.Namespace(op="describe"))
wecom = descriptor["native_sources"]["wecom"]
assert wecom["read_only"] and not wecom["message_bodies"]
assert (sources / wecom["reference"]).is_file()
for language in ("en","zh-Hans"):
    assert (mac / "Resources/SourceGuides/wecom" / f"{language}-human.md").is_file()
    assert (mac / "Resources/GuideImages/wecom" / f"{language}.svg").is_file()
assert set(descriptor["sources"]) == known
assert set(descriptor["groups"]["oddot"]["members"]) == known
known.add("oddot")  # Settings help is separate from the data-source catalog.
root = mac / "Resources/Guides"
docs = set(root.glob("*/*.md"))
expected = {
    root / member / f"{language}-{role}.md"
    for member in known
    for language in ("en", "zh-Hans")
    for role in ("human", "agent")
}
assert docs == expected and known, (docs - expected, expected - docs)
commands = set()
references = {
    sources / "oddot_connectors/local_agents/ONBOARDING.md",
    sources / "docs/WECHAT_LOCAL.md",
}
scopes = {"zoom": ZOOM_SCOPES, "feishu": FEISHU_SCOPES, "gmail": ["gmail.readonly"]}
assert set(PAGES) == set(known)
assert len(known) == 22 and {"ncepu", "wechat"}.isdisjoint(known)
assert set(descriptor["optional_packages"]) == {"wechat"}
with tempfile.TemporaryDirectory() as temp:
    subprocess.run([sys.executable, "-B", mac / "Tools/Exchange/build.py"], check=True)
    fixture = Path(temp) / "Oddot-WeChat.zip"
    subprocess.run(
        [sys.executable, sources / "tools/package_wechat.py", "--fixture", fixture], check=True
    )
    with zipfile.ZipFile(fixture) as z:
        assert z.testzip() is None
        assert json.loads(z.read("manifest.json"))["id"] == "wechat"
        for lang in ["zh-Hans", "en"]:
            for role in ["agent", "human"]:
                body = z.read(f"{lang}-{role}.md").decode()
                for token in (
                    ["## 用户操作", "## 需要的权限"]
                    if lang == "zh-Hans"
                    else ["## What to do", "## Permissions"]
                ):
                    assert token in body
for path in docs:
    body = path.read_text()
    assert not re.search(r"Oddot 连接器|内置连接器|内置来源|Oddot Connector\b", body), path
    assert body.startswith("# ") and "## " in body
    member = path.parent.name
    if path.name.startswith("zh-Hans"):
        assert "## 用户操作\n" in body and "## 需要的权限\n" in body, path
    else:
        assert "## What to do\n" in body and "## Permissions\n" in body, path
    assert not re.search(
        r"微信|wechat|local-wx-reader|ncepu|华电邮箱", body, re.IGNORECASE
    ), path
    if member == "oddot" or member in SOURCES:
        assert "~/Applications/Oddot.app" in body or member == "calendar", path
        assert not re.search(r"Oddot (Messages|Browser|WhatsApp)", body), path
    assert not re.search(
        r"/Users/|(?:ya29\.|1//|gh[pousr]_|ntn_|sk-)[A-Za-z0-9_-]{12,}|\d{9,}|BEGIN [A-Z]+ KEY|[a-zA-Z0-9_-]+@\S+\.\w+",
        body,
    ), path.name
    if member == "x":
        assert "ZIP" in body and not any(v in body for v in ("chrome://extensions", "注册扩展", "x install", "x check")), path
    if member == "feishu":
        assert "offline_access" in body and "install-cli" not in body, path
    if member == "github":
        assert "install_gh" not in body, path
    if member == "gmail":
        assert "OAuth" in body and ("应用专用密码" in body or "app password" in body.lower()), path
    if path.name.endswith("-human.md"):
        locale = int(path.name.startswith("en-"))
        title = body.splitlines()[0][2:]
        assert body == render(member, title, locale), (path, "regenerate using ConnectorGuides.py")
        sections = body.split("\n\n## ")
        assert len(sections) == 5, (path, "user setup, permission, scope and verification required")
        for i, minimum in [(1, 3), (2, 1)]:
            numbers = re.findall(r"(?m)^(\d+)\. ", sections[i])
            assert minimum <= len(numbers) <= 9, path
            assert [int(n) for n in numbers] == list(range(1, len(numbers)+1)), path
        assert "status.json" not in body and "last_ok" not in body and "last_error" not in body
    if path.name.endswith("-agent.md"):
        for scope in scopes.get(member, []):
            assert f"`{scope}`" in body, (path, scope)
        assert f"- id · `{path.parent.name}`" in body
        ref = re.search(r"(?:源码参考（运行时无需此文件）|Source reference \(optional\)) · `([^`]+)`", body)[1]
        assert (sources / ref).is_file(), ref
        references.add(sources / ref)
        prefix = '"$HOME/Applications/Oddot.app/Contents/MacOS/Oddot" --connector --cli '
        lines = ["oddot-connect " + line[len(prefix):] for line in body.splitlines() if line.startswith(prefix)]
        assert ".venv/bin/" not in body and "Oddot 连接器.app" not in body
        assert lines and body.count("```") == 4
        if member in SOURCES and member != "calendar":
            assert all(
                shlex.split(line)[1:3] == ["oddot", member] for line in lines
            ), path
        commands.update(lines)

# Check standalone onboarding examples as well as app guides, including inline
# examples for setup, pauses, migration and revocation. Keep the original count
# of app commands separate from the normalized cross-document count.
examples = {tuple(shlex.split(line)): root for line in commands}
for path in sorted(docs | references):
    body = path.read_text()
    for target in re.findall(r"\]\(([^()\n]+)\)", body):
        link = target.split("#", 1)[0]
        if link and "://" not in link:
            assert (path.parent / link).exists(), (path, "missing link", target)
    for value in re.findall(
        r"(?m)(?:^\s*|`)((?:\.venv/bin/)?oddot-[\w-]+[ \t]+[^`\n]+)", body
    ):
        raw = shlex.split(value)
        examples.setdefault((Path(raw[0]).name, *raw[1:]), path)

normalized = set()
with (
    patch.object(argparse.ArgumentParser, "parse_args", verify),
    patch("os.umask", return_value=0o077),
):
    for argv, path in sorted(examples.items()):
        parsed = check_argv(argv, path)
        if argv[0] != "oddot-connect":
            # Alias and unified CLI must accept the same arguments and defaults.
            routed = ("oddot-connect", argv[0].removeprefix("oddot-"), *argv[1:])
            assert parsed == check_argv(routed, path), (path, "alias mismatch", argv)
            argv = routed
        normalized.add(argv)
print(
    f"Passed {len(docs)} guides, {len(commands)} distinct app CLI lines, "
    f"{len(references)} reference documents, {len(normalized)} distinct CLI examples "
    f"including inline usage and aliases (parse only)"
)
