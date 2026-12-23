"""Check a saved Orca peer using two private, loopback-pinned disposable servers.
No existing Orca device, API, account, workspace or relay may be used.
"""

import importlib.util
import json
import subprocess
import threading
import time
import uuid
from pathlib import Path

spec = importlib.util.spec_from_file_location(
    "isolated", Path(__file__).with_name("check-orca-isolated.py")
)
qa = importlib.util.module_from_spec(spec)
spec.loader.exec_module(qa)


def links(node):
    if isinstance(node, str) and node.startswith("orca://pair?"):
        yield node
    if isinstance(node, dict):
        for item in node.values():
            yield from links(item)
    if isinstance(node, list):
        for item in node:
            yield from links(item)


def test(setup=None):
    with qa.server() as (a, rule, first), qa.server(setup) as (b, _, second):
        assert first != second
        label = "fixture-" + uuid.uuid4().hex

        def local(invoke, *args):
            return invoke(qa.ORCA, *args, "--environment", "local", "--json")

        def remote(*args):
            return a(qa.APP, "--jarvis-id", "orca", *args, "--environment", label)

        code = local(b, "pair", "--address", "127.0.0.1")
        offers = set(links(code))
        assert len(offers) == 1, (
            list(code),
            list(code.get("result", {})),
            code.get("error", {}).get("code"),
        )
        try:
            result = a(
                qa.ORCA,
                "environment",
                "add",
                "--name",
                label,
                "--pairing-code",
                offers.pop(),
                "--json",
            )
        except subprocess.TimeoutExpired:
            raise RuntimeError("Test environment could not pair") from None
        del code
        assert result.get("ok"), result.get("error", {}).get("code")
        print(
            "PASS temporary loopback pairing of separate ORCA environments", flush=True
        )
        tree = local(b, "worktree", "list")["result"]["worktrees"]
        worktree = next(item for item in tree if str(second) in json.dumps(item))
        assert Path(worktree["path"]).resolve() == second
        term = local(
            b,
            "terminal",
            "create",
            "--worktree",
            "id:" + worktree["id"],
            "--command",
            "/bin/sleep 120",
            "--title",
            "Private loopback test",
        )
        handle = term["result"]["terminal"]["handle"]
        assert handle.startswith("term_")
        run = local(
            b,
            "orchestration",
            "run-create",
            "--from",
            handle,
            "--objective",
            "private peer sample",
        )
        rid = run["result"]["runId"]
        assert rid not in json.dumps(local(a, "orchestration", "run-list"))
        found = remote("orchestration", "run-list")
        assert found.get("ok") and rid in json.dumps(found), found.get("error", {}).get(
            "code"
        )
        proof = remote("orchestration", "run-show", "--id", rid)
        assert proof.get("ok") and rid in json.dumps(proof)
        print(
            "PASS Jarvis on test host A sees only B's run when addressed to saved peer B",
            flush=True,
        )
        create = remote(
            "orchestration",
            "task-create",
            "--run",
            rid,
            "--from",
            handle,
            "--spec",
            "synthetic cross-environment task",
        )
        assert create.get("ok"), create.get("error", {}).get("code")
        tid = create["result"]["taskId"]
        assert tid in json.dumps(
            local(b, "orchestration", "task-list", "--from", handle)
        )
        done = local(
            b,
            "orchestration",
            "task-update",
            "--from",
            handle,
            "--id",
            tid,
            "--status",
            "completed",
            "--result",
            "loopback receipt",
        )
        assert done["ok"]
        response = remote("orchestration", "task-list", "--run", rid, "--from", handle)
        assert (
            response["ok"]
            and tid in json.dumps(response)
            and "completed" in json.dumps(response)
        )
        second_box = local(
            b,
            "terminal",
            "create",
            "--worktree",
            "id:" + worktree["id"],
            "--command",
            "/bin/sleep 90",
            "--title",
            "Private mailbox B",
        )
        other = second_box["result"]["terminal"]["handle"]
        assert other.startswith("term_") and other != handle
        msg = remote(
            "orchestration",
            "send",
            "--run",
            rid,
            "--from",
            handle,
            "--to",
            other,
            "--type",
            "question",
            "--subject",
            "synthetic peer",
            "--body",
            "proof-B",
        )
        assert msg.get("ok"), msg.get("error", {}).get("code")
        mid = msg["result"]["messageId"]
        incoming = local(b, "orchestration", "inbox", "--terminal", other, "--full")
        assert incoming["ok"] and any(
            row["id"] == mid and row["body"] == "proof-B"
            for row in incoming["result"]["messages"]
        )
        answer = local(
            b,
            "orchestration",
            "reply",
            "--from",
            other,
            "--id",
            mid,
            "--body",
            "answer-B",
        )
        assert answer.get("ok")
        reply = remote("orchestration", "inbox", "--terminal", "run:" + rid, "--full")
        assert reply.get("ok") and any(
            row["id"] == answer["result"]["messageId"]
            and row["thread_id"] == mid
            and row["body"] == "answer-B"
            for row in reply["result"]["messages"]
        )
        print(
            "PASS paired delivery, exact B mailbox and reply ID via saved environment",
            flush=True,
        )
        if setup:
            assert remote("agent", "list")["result"]["agents"] == []
            launch = remote(
                "agent",
                "launch",
                "--agent",
                "codex",
                "--worktree",
                "id:" + worktree["id"],
                "--surface",
                "chat",
                "--prompt",
                "QA49-peerstart",
            )
            assert (
                launch.get("ok") and launch["result"]["outcome"]["kind"] == "structured"
            )
            chat = "orca_session_id:" + launch["result"]["outcome"]["sessionId"]
            for _ in range(10):
                ready = remote("agent", "read", chat)
                if ready.get("ok") and any(
                    row.get("role") == "assistant"
                    and "QA49-peerstart" in row.get("text", "")
                    for row in ready["result"]["entries"]
                ):
                    break
                time.sleep(0.4)
            else:
                raise AssertionError("paired provider not ready")
            assert not local(a, "agent", "list")["result"]["agents"]
            sent = remote("agent", "send", "--id", chat, "--text=QA49-paired")
            assert sent.get("ok") and sent["result"]["status"] == "accepted"
            ticket = sent["result"]["receipt"]["requestId"]
            result = remote("agent", "wait", ticket, "--timeout", "8")["result"]
            assert (
                result["requestId"] == ticket
                and result["status"] == "done"
                and result["outcome"] == "success"
            )
            assert "orca_session_id:" + result["orcaSessionId"] == chat
            seen = local(b, "agent", "read", chat)["result"]["entries"]
            assert [row.get("text") for row in seen if row.get("role") == "user"] == [
                "QA49-peerstart",
                "QA49-paired",
            ]
            assert seen[-1]["text"] == "local fixture output\nQA49-paired"
            print(
                "PASS real remote Orca agent launch, send, wait and independent peer history, isolated Codex echo",
                flush=True,
            )
        rule.unlink()
        assert remote("orchestration", "run-list").get("error") == "orca_disconnected"
        print(
            "PASS Jarvis writes to peer B, B completes, Jarvis reads outcome, disconnect stops calls"
        )


if __name__ == "__main__":
    spec = importlib.util.spec_from_file_location(
        "chat", Path(__file__).with_name("check-orca-chats.py")
    )
    chat = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(chat)
    with chat.ThreadingHTTPServer(("127.0.0.1", 0), chat.Synthetic) as listener:
        threading.Thread(target=listener.serve_forever, daemon=True).start()
        try:
            test(chat.prepare(listener, {}))
        finally:
            listener.shutdown()
