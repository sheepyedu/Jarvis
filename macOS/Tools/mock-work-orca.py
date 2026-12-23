#!/usr/bin/python3
"""Isolated CLI contract. A repeated send fails even if the message is identical."""
from pathlib import Path
import json
import sys

args = sys.argv[1:]
if args == ["environment","list","--json"]:
    print(json.dumps(dict(ok=True,result=dict(environments=[dict(id="fixture-remote",name="Build Mac")]))))
    sys.exit(0)
if args == ["agent","list","--environment","local","--json"]:
    print(json.dumps(dict(ok=True,result=dict(agents=[
        dict(orcaSessionId="design-01",kind="chat",agent="claude",title="Exhibition design",workspace="Studio",state="idle"),
        dict(orcaSessionId="release-02",kind="chat",agent="codex",title="Release checklist",workspace="Studio",state="idle"),
        dict(orcaSessionId="review-03",kind="chat",agent="antigravity",title="Review the gallery",workspace="Studio",state="idle"),
        dict(orcaSessionId="excluded",kind="terminal",agent="codex",title="Excluded terminal",state="idle")
    ]))))
    sys.exit(0)
assert args[-3:] == ["--environment", "fixture-remote", "--json"]
cmd = args[:-3]
state = Path(__file__).with_suffix(".state")
stage = state.read_text() if state.exists() else "fresh"
code = 0
if cmd[:2] == ["agent", "send"]:
    assert stage == "fresh" and cmd[2:] == ["--id", "orca_session_id:demo", "--text=one request / 合成数据"]
    result = dict(status="accepted", receipt=dict(orcaSessionId="demo", requestId="test-ticket", delivery="admitted_queued"))
    state.write_text("sent")
elif cmd[:2] == ["agent", "wait"]:
    assert cmd[2:4] == ["test-ticket","--timeout"] and cmd[4:] in (["5"], ["1"])
    assert stage in ("sent", "delayed")
    if stage == "sent":
        result = dict(orcaSessionId="demo",status="timed_out", stage="queued", requestId="test-ticket")
        state.write_text("delayed")
        code = 2
    else:
        result = dict(orcaSessionId="demo",status="done", outcome="success", turn="shared", requestId="test-ticket")
        state.write_text("done")
else:
    assert stage == "done" and cmd == ["agent", "read", "orca_session_id:demo", "--limit", "100"]
    result = dict(orcaSessionId="demo",kind="chat",entries=[dict(role="assistant",text="fixture reply")])
print(json.dumps(dict(ok=True,result=result)))
sys.exit(code)
