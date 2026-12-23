"""Run against a specified trusted test host. No installation or agent invocation."""

import base64
import hashlib
import importlib.util
import re
import subprocess
import sys
import tempfile
import uuid
from pathlib import Path

path = Path(__file__).resolve().parents[1] / "Resources/JarvisID/runtime.py"
args = sys.argv[1:]
assert (
    len(args) == 2
    and re.fullmatch(r"[A-Za-z0-9_.-]+", args[0])
    and not args[0].startswith("-")
)
host, expected = args
ssh = [
    "/usr/bin/ssh",
    "-T",
    "-oBatchMode=yes",
    "-oStrictHostKeyChecking=yes",
    "-oForwardAgent=no",
    "-oClearAllForwardings=yes",
    "-oConnectTimeout=7",
    "--",
    host,
]


def check(command):
    return subprocess.check_output(ssh + [command], timeout=18, text=True).strip()


info = check("hostname; findmnt -n -o FSTYPE -T /var/tmp").splitlines()
assert info == [expected, "overlay"], "Only use a verified ephemeral overlay"
root = check("umask 077; mktemp -d /var/tmp/jarvis-test.XXXXXXXX")
assert re.fullmatch(r"/var/tmp/jarvis-test\.[a-zA-Z0-9]{8}", root)
with tempfile.TemporaryDirectory() as sample:
    copy = Path(sample) / "isolated.py"
    source = path.read_text()
    assert source.count("Path.home()/'.jarvis-id'") == 1
    copy.write_text(source.replace("Path.home()/'.jarvis-id'", "Path('" + root + "')"))
    spec = importlib.util.spec_from_file_location("sample", copy)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    a, b = ["jarvis_session_id:" + str(uuid.uuid4()) for _ in range(2)]

    def send(sender, op, **kw):
        packet = {
            "version": 1,
            "op": op,
            "request": str(uuid.uuid4()),
            "actor": sender,
            "args": kw,
            "host": True,
            "remote": host,
        }
        answer = module.route(Path(sample), packet)
        assert answer["ok"], (op, answer.get("error"))
        return answer["result"]

    try:
        for user in (a, b):
            send(
                user,
                "session.register",
                device="mac-test" if user == a else "linux-test",
            )
        doc = send(a, "doc.create", title="跨机会话验证", members=[b])["id"]
        send(a, "doc.update", doc=doc, section="spec", body="v1")
        change = send(b, "doc.read", doc=doc)
        assert change["unread"] == 1 and change["changes"][0]["body"] == "v1"
        send(a, "doc.update", doc=doc, section="spec", body="v2", base=1)
        assert send(b, "doc.ack", doc=doc, through=1)["unread"] == 1
        assert not send(b, "check", peek=True)["items"]
        print("PASS SSH remote revisions, read cursor and silent updates", flush=True)
        raw = bytes(range(256)) * 1457
        digest = hashlib.sha256(raw).hexdigest()
        upload = str(uuid.uuid4())
        for offset in range(0, len(raw), 262144):
            part = raw[offset : offset + 262144]
            status = send(
                a,
                "attachment.chunk",
                doc=doc,
                upload=upload,
                offset=offset,
                data=base64.b64encode(part).decode(),
                name="sample.bin",
                final=False,
            )
            assert status["next"] == offset + len(part)
        result = send(
            a,
            "attachment.chunk",
            doc=doc,
            upload=upload,
            offset=len(raw),
            data="",
            name="sample.bin",
            final=True,
            sha256=digest,
        )
        key = result["section"]
        copied = b""
        while len(copied) < len(raw):
            part = send(b, "attachment.read", doc=doc, id=key, offset=len(copied))
            copied += base64.b64decode(part["chunk"])
        assert copied == raw
        print("PASS SSH binary round trip", len(raw), "bytes", flush=True)
        run = send(a, "run.create", objective="synthetic", members=[b])["id"]
        task = send(a, "task.create", spec="read attachment")["id"]
        dispatch = send(a, "worker.start", task=task, to=b, attachments=[key])["id"]
        msg = send(b, "check")["items"][0]
        assert msg["dispatch"] == dispatch and msg["attachments"] == [key]
        # Exercise the shipped receiver from stdin, with the system Python as a
        # deterministic provider. No scripts, credentials or CLI setup on the host.
        worker = path.with_name("worker.py").read_text()
        runtime_source = source.split("\nif __name__ ==")[0]
        worker_source = (
            worker[: worker.index("spec = importlib.util")]
            + worker[worker.index("def command(") :].split("\nif __name__ ==")[0]
        )
        checker = """import hashlib,sys,pathlib
data=sys.stdin.read()
assert "read attachment" in data
path=data.split("File: ")[-1].strip()
print(hashlib.sha256(pathlib.Path(path).read_bytes()).hexdigest())
"""
        script = f"""import types, os, tempfile, sys
from pathlib import Path
root=Path({root!r})
os.chdir(root)
os.umask(0o077)
os.environ.clear()
os.environ.update(HOME=str(root),TMPDIR=str(root),PATH="/usr/bin:/bin")
tempfile.tempdir=str(root)
runtime=types.ModuleType("runtime")
exec({runtime_source!r},runtime.__dict__)
exec({worker_source!r})
bot=Worker(root,{b!r},{a!r},root,"fixture",[sys.executable,"-I","-S","-B","-c",{checker!r}])
job=bot.next_dispatch()
assert job["dispatch"]=={dispatch!r}
assert bot.run(job)=="completed" and bot.next_dispatch() is None
print("completed")
"""
        assert (
            subprocess.check_output(
                ssh + ["python3 -I -S -B -"], input=script, text=True, timeout=55
            ).strip()
            == "completed"
        )
        print(
            "PASS foreground SSH worker verified local attachment with an isolated Python subprocess",
            flush=True,
        )
        assert send(a, "check")["items"][0]["text"] == digest
        print("PASS SSH dispatch, file reference and callback")
    finally:
        assert (
            check(
                "python3 -I -S -B -c \"import shutil;shutil.rmtree('"
                + root
                + "')\" && test ! -e "
                + root
                + " && echo removed"
            )
            == "removed"
        )
        print("PASS ephemeral remote test store removed")
