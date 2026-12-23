"""Isolated local bulletin board ACL, request and grant-fence tests."""
import concurrent.futures
import importlib.util
import tempfile
import uuid
from pathlib import Path

spec = importlib.util.spec_from_file_location(
    "runtime", Path(__file__).resolve().parents[1] / "Resources/JarvisID/runtime.py"
)
service = importlib.util.module_from_spec(spec)
spec.loader.exec_module(service)


def test(root):
    a, b, c, d = ["jarvis_session_id:" + str(uuid.uuid4()) for _ in range(4)]

    def rpc(who, op, host=False, ok=True, request=None, **args):
        packet = {
            "version": 1, "actor": who, "host": host, "op": op,
            "request": request or str(uuid.uuid4()), "args": args,
        }
        result = service.execute(root, packet)
        assert result["ok"] == ok, (op, result.get("error"))
        return result.get("result", {})

    for who in (a, b, c, d):
        rpc(who, "session.register", True, device="Mac" if who != d else "Other")
    def group(first, *members):
        return rpc(first, "session.boards", True, members=list(members), ensure=True)["boards"]

    with concurrent.futures.ThreadPoolExecutor(4) as pool:
        boards = list(pool.map(lambda _: group(a), range(8)))
    assert all(row == boards[0] for row in boards)
    first, = boards[0]
    second, = group(c)
    assert first != second
    personal = rpc(a, "doc.create", True, title="Private")["id"]
    for member in (a, b):
        rpc(member, "session.boards", False, False, members=[a, b], ensure=True)
    rpc(a, "session.boards", True, False, members=[d], ensure=True)
    rpc(a, "doc.member", True, False, doc=first, member=b, role="write")
    assert group(a, b) == [first]
    rpc(b, "doc.read", False, False, doc=personal)
    rpc(b, "doc.read", False, False, doc=second)
    rpc(b, "doc.update", doc=first, body="Hello", request="note")
    assert set(group(b, a, c)) == {first, second}
    for member in (a, b, c):
        docs = [doc for doc in rpc(member, "doc.list")["items"] if doc.get("autoBoard")]
        assert len(docs) == 2 and {x["id"] for x in docs} == {first, second}
        assert all(uuid.UUID(doc["title"]) and set(doc["roles"]) == {a, b, c} for doc in docs)
        assert rpc(member, "doc.read", doc=first)["changes"][0]["body"] == "Hello"
        rpc(member, "doc.ack", doc=first, through=1)
    rpc(a, "doc.update", doc=second, body="Private to group")
    print("PASS UUID, concurrent open, same-device host grant, two-way board visibility, private document isolation")
    assert group(c) == [second]
    rpc(a, "doc.read", False, False, doc=second)
    rpc(c, "doc.read", False, False, doc=first)
    assert group(b, a) == [first]
    assert group(a) == [first]
    rpc(b, "doc.update", False, False, doc=first, body="Hello", request="note")
    rpc(b, "request.show", False, False, id="note")
    assert group(a, b) == [first]
    rpc(b, "doc.update", False, False, doc=first, body="Hello", request="note")
    assert rpc(b, "doc.read", doc=first)["seen"] == 0
    assert len(rpc(a, "doc.read", doc=first, after=0)["changes"]) == 1
    print("PASS leave, rejoin, stale receipt rejection, cursor reset, preserved original versions")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as target:
        test(Path(target) / "synthetic")

