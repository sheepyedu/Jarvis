"""Offline macOS DSH startup regression test. No prompts, account or network.
Run with --app path/to/MemoraX Work.app. Use --source-terminal before packaging.
"""
import argparse
import json
import os
from pathlib import Path
import pty
import re
import select
import subprocess
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]
HOME = Path.home()
DSH = "DeepSeek Harness.app/Contents/Resources/runtime/cli/bin/dsh"


def check(condition, name):
    if not condition:
        raise AssertionError(name)
    print("PASS", name, flush=True)


def sandbox(tmp, store, workspace):
    # Use the production Swift factory, including its canonicalization rules.
    bridge = (ROOT / "Jarvis/WorkBridge.swift").read_text()
    isolation = re.search(r"(?ms)^enum WorkChildIsolation\s*\{.+?^\}", bridge).group()
    source = tmp / "probe.swift"
    binary = tmp / "probe"
    source.write_text("import Foundation\nimport Darwin\n" + isolation + """
let argv = CommandLine.arguments
let args = WorkChildIsolation.arguments(root: URL(fileURLWithPath:argv[1]),
                                         directory: URL(fileURLWithPath:argv[2]))
FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject:args))
""")
    subprocess.run(["xcrun", "swiftc", source, "-o", binary], check=True)

    def policy(root, cwd):
        return json.loads(subprocess.check_output([binary, root, cwd]))

    args = policy(store, workspace)
    nested = workspace / "subfolder"
    nested.mkdir()
    check(policy(store, nested) == args, "nested workspace uses the same policy")
    alias = tmp / "alias"
    alias.mkdir()
    (alias / "Workspace").symlink_to(workspace, target_is_directory=True)
    for root, cwd, label in [(store, tmp, "outside folder"), (store, store / "Workspace2", "prefix match"),
                             (alias, alias / "Workspace", "symlinked workspace")]:
        other = policy(root, cwd)
        check("JARVIS_WORKSPACE" not in other[-1] and "file-read-metadata" not in other[-1],
              "no workspace exception for " + label)
    args[-1] += """
(deny network*)
(deny file-read* file-write* (subpath (param "REAL_PROFILE")))
(deny file-read* file-write* (subpath (param "REAL_STORE")))
(deny file-write* (subpath (param "REAL_HOME")))
(deny mach-lookup (global-name "com.apple.securityd"))"""
    return ["/usr/bin/sandbox-exec", "-D", "REAL_PROFILE=" + str(HOME / ".dsh"),
            "-D", "REAL_STORE=" + str(HOME / "Library/Application Support/Jarvis"),
            "-D", "REAL_HOME=" + str(HOME)] + args


def check_pty(command, context):
    master, slave = pty.openpty()
    try:
        with subprocess.Popen(command, stdin=slave, stdout=slave, stderr=slave, **context) as child:
            os.close(slave)
            slave = None
            try:
                for action in (b"/new\r", b"/exit\r"):
                    data = bytearray()
                    until = time.monotonic() + 20
                    while time.monotonic() < until and child.poll() is None:
                        if select.select([master], [], [], 0.2)[0]:
                            data.extend(os.read(master, 65536))
                            if "DSH › ".encode() in data:
                                break
                    check(b"read-only" in data and "DSH › ".encode() in data, "terminal session ready")
                    os.write(master, action)
                until = time.monotonic() + 8
                while child.poll() is None and time.monotonic() < until:
                    if select.select([master], [], [], 0.2)[0]:
                        try:
                            if not os.read(master, 65536):
                                break
                        except OSError:
                            break
                check(child.wait(timeout=3) == 0, "clean terminal exit")
            finally:
                if child.poll() is None:
                    child.terminate()
    finally:
        os.close(master)
        if slave is not None:
            os.close(slave)


def run(args, tmp):
    resources = args.app.resolve() / "Contents/Resources"
    python = [resources / "Connector/python/bin/python3.12", "-I", "-B"]
    terminal = (ROOT / "Resources" if args.source_terminal else resources) / "JarvisDSH/terminal.py"
    cli = args.cli.resolve() if args.cli else next(path for base in (Path("/Applications"), HOME / "Applications")
                                                  if (path := base / DSH).is_file())
    home = tmp / "home"
    store = home / "Library/Application Support/Jarvis"
    workspace = store / "Workspace"
    workspace.mkdir(parents=True)
    (store / "hidden").mkdir()
    (store / "hidden/item").write_text("fixture")
    (store / "private").write_text("fixture")
    (workspace / "link").symlink_to(store / "hidden/item")
    (home / ".dsh").mkdir()
    env = dict(HOME=str(home), CFFIXED_USER_HOME=str(home), DSH_HOME=str(home / ".dsh"),
               TMPDIR=str(tmp) + "/", USER=os.environ["USER"], LOGNAME=os.environ["USER"],
               LANG="en_US.UTF-8", PATH="/usr/bin:/bin:/usr/sbin:/sbin", TERM="xterm-256color")
    context = dict(cwd=workspace, env=env, start_new_session=True)
    sb = sandbox(tmp, store, workspace)

    def offline(label, source, *options):
        result = subprocess.run(sb + python + ["-c", source, *options], timeout=30,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, **context)
        check(result.returncode == 0, label)

    offline("parent stat, workspace I/O, five forbidden sibling accesses and safe ACP diagnostics", """
from pathlib import Path
import runpy,sys
work = Path.cwd()
parent = work.parent
parent.stat()
(work/'example').write_text('ok')
assert (work/'example').read_text() == 'ok'
for attempt in [lambda:list(parent.iterdir()), lambda:(parent/'hidden/item').stat(),
                lambda:(parent/'private').read_text(), lambda:(work/'link').read_text(),
                lambda:(parent/'other').write_text('x')]:
    try:
        attempt()
    except PermissionError:
        continue
    raise AssertionError()
classify = runpy.run_path(sys.argv[1])['request_error']
for signature, category in [('cannot resolve', 'workspace'), ('401', 'authentication'),
                            ('429', 'quota'), ('econnreset', 'network'), ('403','access denied'),
                            ('invalid model', 'model unavailable'), ('unknown', 'request failed')]:
    reply = classify('session/new', {'code':-32603, 'data':{'details':signature + ' REDACTME'}})
    assert category in reply and 'REDACTME' not in reply
""", terminal)
    result = subprocess.run(sb + python + [terminal, "/usr/bin/false"], timeout=10,
                            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, **context)
    check(result.returncode == 1 and b"closed the connection" in result.stdout and
          not list(tmp.glob("Jarvis-DSH-pty-*")), "failed ACP initialization is reported and cleaned up")
    patch = tmp / "scope.yml"
    for mode in ("chat", "desktop"):
        rules = ("- id: sandbox-policy\n  config:\n    mode: read-only\n    workspaceRoot: !!js process.cwd()\n"
                 "- id: approval\n  config:\n    policy: ask\n")
        if mode == "chat":
            rules += "- id: session-persistence-jsonl\n  config:\n    root: " + json.dumps(str(tmp / "sessions")) + "\n"
        patch.write_text(rules)
        offline(mode + " ACP initialize and session/new", """
import subprocess, json, sys, os, time
with subprocess.Popen([sys.argv[1], 'acp', '--patch', sys.argv[2]], stdin=subprocess.PIPE,
                      stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True) as child:
    try:
        for idx, name, params in [(1,'initialize',dict(protocolVersion=1, clientCapabilities={})),
                                  (2,'session/new',dict(cwd=os.getcwd(), mcpServers=[]))]:
            print(json.dumps(dict(jsonrpc='2.0', id=idx, method=name, params=params)), file=child.stdin, flush=True)
            for line in child.stdout:
                message = json.loads(line)
                if message.get('id') == idx and 'method' not in message:
                    assert 'result' in message
                    if idx == 2:
                        assert message['result']['sessionId']
                    break
            else:
                raise AssertionError()
            if idx == 1:
                time.sleep(0.55)
    finally:
        child.stdin.close()
        child.wait(timeout=5)
""", cli, patch)
    check_pty(sb + ["/usr/bin/script", "-q", "/dev/null"] + python +
              [terminal, cli, "--permission", "read-only", "--model", "", "--effort", ""], context)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=HOME / "Applications/MemoraX Work.app")
    parser.add_argument("--cli", type=Path)
    parser.add_argument("--source-terminal", action="store_true")
    with tempfile.TemporaryDirectory(prefix="Jarvis-DSH-check-") as temp:
        run(parser.parse_args(), Path(temp).resolve())
