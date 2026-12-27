#!/usr/bin/env python3
"""Exercise the actual stdio transport on a throwaway corpus. No login or live input."""
import contextlib
import json
import os
from pathlib import Path
import subprocess
import shutil
import sys
import tempfile
import uuid


def mcp_tempdir():
    # Keep all other test files in the caller's isolated profile. The signed
    # child resolves this one 0700 UUID directory via NSTemporaryDirectory.
    if os.uname().sysname == "Darwin":
        return subprocess.check_output(["/usr/bin/getconf", "DARWIN_USER_TEMP_DIR"], text=True).strip()
    return tempfile.gettempdir()


@contextlib.contextmanager
def session(kind="organize", stage="increment"):
    suffix = str(uuid.uuid4()).upper()
    # DreamHarness resolves the caller's unique directory under NSTemporaryDirectory().
    with tempfile.TemporaryDirectory() as sandbox, contextlib.ExitStack() as cleanup:
        home = Path(sandbox)
        directory = Path(mcp_tempdir()) / ("Jarvis-Dream-" + suffix)
        directory.mkdir(mode=0o700)
        cleanup.callback(shutil.rmtree,directory)
        rows = [dict(collection="event", id=f"e{i}", ref=f"ref{i}", source="mock",
                     label=f"source {i}", body=f"event test {i}") for i in range(80)]
        rows += [dict(collection="memory", id="m1", label="project", body="test", source="projects"),
                 dict(collection="todo", id="t1", label="current action", body="test", source="todo")]
        contract = dict(key="test", kind=kind, attempt=1, stage=stage)
        (directory / "corpus.json").write_text(json.dumps(rows if kind=="organize" else []))
        (directory / "contract.json").write_text(json.dumps(contract))
        env=dict(os.environ,HOME=sandbox,CFFIXED_USER_HOME=sandbox,TMPDIR=str(directory.parent))
        with subprocess.Popen([sys.argv[1], "--dream-mcp", suffix], env=env, text=True,
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
            def rpc(method, **params):
                print(json.dumps(dict(jsonrpc="2.0", id=1, method=method, params=params)),
                      file=proc.stdin, flush=True)
                line=proc.stdout.readline()
                assert line, (method,proc.wait())
                return json.loads(line)["result"]

            def call(name, fail=False, **args):
                response=rpc("tools/call",name=name,arguments=args)
                body=response["content"][0]["text"]
                assert response["isError"] is fail, (name,body[:120])
                return body if fail else json.loads(body)

            try:
                yield directory, {t["name"]:t for t in rpc("tools/list")["tools"]}, call
            finally:
                proc.stdin.close()


with session() as (directory, tools, call):
    for name in ("memory_create","memory_update","todo_create","todo_update"):
        assert tools[name]["annotations"]["readOnlyHint"] is False
        assert "evidence" in tools[name]["inputSchema"]["properties"]
    assert "private" in tools["memory_create"]["inputSchema"]["properties"]["isPrivate"]["description"].lower()
    assert "remaining" in call("dream_complete",fail=True,summary="early")
    assert len(call("memory_lookup",limit=500)["items"])==1
    assert "remaining" in call("dream_complete",fail=True,summary="early")
    call("todo_lookup")
    page=call("timeline_search",queries=["absent"]*9+["test"],limit=3000)
    assert page["next_offset"]==48
    assert len(call("timeline_search",queries=["test"],offset=48,limit=3000)["items"])==32
    ids=[f"e{i}" for i in range(80)]
    assert call("evidence_get", id="e1", ids=None, offset=0, limit=1)["items"][0]["id"] == "e1"
    assert "offset" in call("evidence_get", fail=True, id="e1", offset=3)
    assert "ids" in call("evidence_get", fail=True, id="e1", ids=["e2"])
    page=call("evidence_get",ids=ids,limit=500)
    second=call("evidence_get",ids=ids,offset=page["next_offset"],limit=500)
    assert [row["id"] for row in page["items"]+second["items"]]==ids
    assert len(call("evidence_get",ids=ids[:18])["items"])==18
    assert call("evidence_get",ids=["unavailable"])["unavailable"]==["unavailable"]
    assert "evidence" in call("memory_create",fail=True,category="people",title="example",body="test",evidence=["bad"])
    call("memory_create",category="people",title="example",body="test",evidence=ids[:18])
    call("memory_create",category="people",title="example",body="corrected",evidence=ids[:18])
    call("memory_update",id="m1",appendBody="revision",evidence=["e1"])
    call("todo_update",id="t1",done=True,completionReason="verified",evidence=["e3"])
    call("todo_create",text="next action",evidence=["e2"])
    call("memory_update",fail=True,id="m1",importance=1,evidence=["e1"])
    call("todo_update",fail=True,id="m1",text="wrong",evidence=["e1"])
    call("memory_update",fail=True,id="m1",isPrivate=False,evidence=["e1"])
    discard=call("todo_create",text="discarded",evidence=["e1"])["key"]
    assert len(call("dream_changes",discard=discard)["pending"])==4
    batch=call("dream_changes",memory_update=[dict(id="m1",appendBody="batch",evidence=["e2"]),dict(id="typo",evidence=["e1"])],
               todo_create=[dict(text="remove",evidence=["e1"])])
    assert batch["needs_fix"]==1 and batch["pending"]==5
    assert [s["status"] for s in batch["results"]]==["staged","fix","staged"]
    assert len(call("dream_changes",discard=batch["results"][2]["key"])["pending"])==4
    assert not (directory/"submitted.json").exists()
    assert "patches[0].id" in call("dream_complete",fail=True,summary="fix",patches=[dict(id="bogus",evidence=["e1"])])
    assert call("dream_complete",summary="test")["received"]
    assert call("dream_complete",summary="test")["received"]
    call("todo_create",fail=True,text="too late",evidence=["e1"])
    saved=json.loads(json.loads((directory/"submitted.json").read_text())["text"])
    assert len(saved["edits"])==2 and len(saved["patches"])==2
    assert saved["edits"][0]["arguments"]["body"]=="corrected"
    assert saved["edits"][0]["evidence"]==ids[:18]
    assert any(x.get("completionReason")=="verified" for x in saved["patches"])
    assert any(x.get("appendBody")=="batch" for x in saved["patches"])
    assert "discarded" not in str(saved)

for stage in ("late","daily","weekly","monthly","audit"):
    with session(stage=stage) as (_,tools,call):
        assert "memory_update" in tools
        assert "remaining" in call("dream_complete",fail=True,summary="early")
with session("report",None) as (_,tools,call):
    assert set(tools)=={"dream_complete"}
    call("todo_create",fail=True,text="blocked",evidence=["e1"])
    assert call("dream_complete",body="report")["received"]
print("PASS real MCP transport: scope, all-required, pagination, proposals, privacy, correction, idempotence, report")

