"""Run only as a child of RecordingMemoryChecks. Uses generated data and a fake audio client."""
import json
import os
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "connectors"))
from jarvis_connectors import just_press_record as audio
from jarvis_connectors.just_press_record.listener import tool_result
from jarvis_connectors.just_press_record.memory import desktop

root = Path(sys.argv[1])
home = root / "just-press-record"
src = root / "input" / "test.m4a"
src.write_bytes(b"fixture only")
os.utime(src, (1000, 1000))


def render(file, *args):
    if not args:
        return {"duration": 9, "created": 946684900}
    _, _, speed, clip = args
    clip.write_bytes(b"fixture")
    return {"rendered": 9 / speed}


def hear(clip, duration, context, notes, *, service):
    def invoke(name, **args):
        answer = tool_result(dict(threadId="fixture", tool=name, arguments=args), None, "fixture", service)
        return json.loads(answer["contentItems"][0]["text"])

    assert invoke("memory_catalog")["count"] == 3
    assert len(invoke("memory_search", query="生活示例")["items"]) == 1
    assert len(invoke("memory_search", query="冷冻术语")["items"]) == 1
    hit = invoke("memory_search", query="试验室海棠")["items"][0]
    change = dict(id=hit["id"], appendBody="校样已交", quote="校样已交")
    assert invoke("memory_update", **change)["error"] == "read_first"
    assert "revision" in invoke("memory_get", id=hit["id"])
    assert "error" in invoke("memory_update", **change, isPrivate=False)
    assert invoke("memory_update", **change)["status"] == "staged"
    assert invoke("memory_create", category="knowledge", title="展览进度", body="校样已交",
                  memoryDomain="work", quote="校样已交")["status"] == "staged"
    assert invoke("memory_create", category="knowledge", title="没听到的事", body="隐含猜测",
                  quote="原文没有这句话")["status"] == "staged"
    assert invoke("memory_catalog")["count"] == 3
    return "solo", [dict(s=0, e=2, speaker="我", kind="关键", text="校样已交。")]


def transport(request):
    reply = desktop(request)
    if request["op"] == "commit" and reply.get("ok"):
        replay = desktop(request)
        assert replay.get("ok") and replay["changed"] is False
    return reply


result = audio.sync(home, render, hear, bridge=transport)
assert not result["errors"], result["errors"]
assert result["memory_created"] == result["memory_updated"] == result["memory_skipped"] == 1
assert result["completed"] == 1
again = audio.sync(home, render, hear, bridge=transport)
assert again["memory_created"] == again["memory_updated"] == 0 and not again["errors"]
audio.write(home / "settings.json", dict(folder=str(root / "input"), memoryAccess="off"))
try:
    desktop({"op": "tools"})
except RuntimeError as error:
    assert str(error) == "memory_revoked"
else:
    raise AssertionError("grant survived revocation")

