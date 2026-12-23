"""Opt-in isolated local test. A real Codex terminal asks to print a fixed
literal. Never answer the agent's menu. No user credentials or remote hosts.
Run with the path to the Jarvis binary extracted from the release ZIP.
"""

from pathlib import Path
import sys, importlib.util, json, time, threading

spec = importlib.util.spec_from_file_location(
    "chats", Path(__file__).with_name("check-orca-chats.py")
)
chats = importlib.util.module_from_spec(spec)
spec.loader.exec_module(chats)
qa = chats.qa


class Approval(chats.Synthetic):
    def respond(self):
        length = int(self.headers["Content-Length"])
        wire = self.rfile.read(length)
        data = json.loads(wire)
        tools = {
            e.get("name"): e
            for e in data.get("tools", [])
            if e.get("type") == "function"
        }
        tokens = [
            m for m in data.get("input", []) if m.get("type") == "function_call_output"
        ]
        if b"QA50-permission" not in wire or tokens:
            if tokens:
                raise AssertionError("No one should have answered this prompt")
            import io

            self.rfile = io.BytesIO(wire)
            return super().respond()
        print("selected", [k for k in tools if "exec" in k or "shell" in k])
        name = next(t for t in ("exec_command", "shell_command", "shell") if t in tools)
        keys = tools[name]["parameters"]["properties"]
        print("params", list(keys))
        cmd = "/usr/bin/printf 'Jarvis-local-approval'"
        args = (
            {"cmd": cmd}
            if "cmd" in keys
            else {"command": cmd if name != "shell" else ["/bin/sh", "-c", cmd]}
        )
        if "sandbox_permissions" in keys:
            args.update(
                sandbox_permissions="require_escalated",
                justification="Allow one synthetic print with no file or network access?",
            )
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()

        def emit(event, **extra):
            event = "response." + event
            self.wfile.write(
                f"event: {event}\ndata: {json.dumps(dict(type=event, **extra))}\n\n".encode()
            )
            self.wfile.flush()

        part = {
            "type": "function_call",
            "call_id": "call_qa50",
            "id": "fc_qa50",
            "name": name,
            "arguments": json.dumps(args),
            "status": "completed",
        }
        one = {
            "id": "resp_qa50",
            "object": "response",
            "output": [],
            "status": "in_progress",
        }
        emit("created", response=one)
        emit(
            "output_item.added",
            output_index=0,
            item={**part, "arguments": "", "status": "in_progress"},
        )
        emit("output_item.done", output_index=0, item=part)
        emit("completed", response={**one, "status": "completed", "output": [part]})


with chats.ThreadingHTTPServer(("127.0.0.1", 0), Approval) as l:
    threading.Thread(target=l.serve_forever, daemon=True).start()
    profile = {}

    def setup(env, p, f):
        chats.prepare(l, profile)(env, p, f)
        profile.update(env)
        config = f / ".codex/config.toml"
        config.write_text(
            config.read_text().replace(
                'approval_policy = "never"', 'approval_policy = "on-request"'
            )
        )

    with qa.server(setup) as (invoke, rule, p):

        def cmd(*args):
            out = invoke(qa.APP, "--jarvis-id", "orca", *args, "--environment", "local")
            if not out.get("ok"):
                print("FAIL", args[0:2], str(out.get("error"))[:240])
                return {}
            return out["result"]

        tree = invoke(qa.ORCA, "worktree", "list", "--environment", "local", "--json")[
            "result"
        ]["worktrees"]
        sel = "id:" + next(x["id"] for x in tree if Path(x["path"]).resolve() == p)
        ctrl = invoke(
            qa.ORCA,
            "terminal",
            "create",
            "--environment",
            "local",
            "--worktree",
            sel,
            "--command",
            "/bin/sleep 110",
            "--title",
            "Synthetic coordinator",
            "--json",
        )["result"]["terminal"]["handle"]

        def co(*a):
            return cmd("orchestration", *a, "--from", ctrl)

        run = co("run-create", "--objective", "isolated local approval QA")["runId"]
        attach = p / "synthetic.txt"
        attach.write_text("synthetic Jarvis QA only")
        def bots():
            listed = invoke(qa.ORCA, "bot", "list", "--environment", "local", "--json")
            assert (
                listed["ok"]
                and not listed["result"]["bots"]
                and not listed["result"].get("unreachable")
            )

        bots()
        offer = invoke(
            qa.ORCA,
            "bot",
            "create",
            "--offer",
            "--name",
            "jarvis-qa-test-only",
            "--purpose",
            "Isolated owner QA only",
            "--environment",
            "local",
            "--json",
        )
        print("empty profile offer reason", offer.get("error", {}).get("message", "")[:180])
        print(
            "bot offer in empty profile",
            offer.get("ok"),
            offer.get("error", {}).get("code"),
        )
        bots()
        post = invoke(
            qa.APP,
            "--jarvis-id",
            "orca",
            "orchestration",
            "send",
            "--to",
            "bot:jarvis-qa-test-only",
            "--item",
            "1",
            "--file",
            str(attach),
            "--subject",
            "isolated QA",
            "--body",
            "synthetic QA",
            "--from",
            ctrl,
            "--environment",
            "local",
        )
        assert not post["ok"] and "no bot" in post["error"]["message"].lower()
        print(
            "PASS unconfigured bot item/file rejected. No successful bot delivery claimed."
        )

        import shlex

        envkeys = [
            "HOME",
            "CFFIXED_USER_HOME",
            "CODEX_HOME",
            "OPENAI_BASE_URL",
            "TMPDIR",
            "PATH",
        ]
        safe = " ".join(k + "=" + shlex.quote(profile[k]) for k in envkeys)
        shell = (
            f"env {safe} codex --no-daemon -a on-request -s read-only --no-alt-screen"
        )
        start = invoke(
            qa.ORCA,
            "terminal",
            "create",
            "--environment",
            "local",
            "--worktree",
            sel,
            "--command",
            shell,
            "--title",
            "Synthetic worker only",
            "--json",
        )
        t = start["result"]["terminal"]["handle"]

        def screen():
            v = invoke(
                qa.ORCA,
                "terminal",
                "read",
                "--terminal",
                t,
                "--screen",
                "--environment",
                "local",
                "--json",
            )
            return "\n".join(v["result"]["terminal"]["tail"])

        for _ in range(20):
            if "gpt-6.3-astra" in screen():
                break
            time.sleep(0.3)
        else:
            raise AssertionError("isolated terminal never became ready")
        worker = co(
            "worker-start",
            "--spec",
            "QA50-permission",
            "--terminal",
            t,
            "--keep-open",
            "--timeout-ms",
            "9000",
        )
        assert worker["state"] == "ready"
        for _ in range(16):
            current = screen()
            if (
                "Would you like to run the following command?" in current
                and "/usr/bin/printf 'Jarvis-local-approval'" in current
            ):
                break
            time.sleep(0.4)
        else:
            raise AssertionError("human-only permission prompt missing")
        for _ in range(10):
            x = cmd(
                "orchestration",
                "worker-show",
                "--dispatch",
                worker["dispatchId"],
                "--full",
            )
            watch = x["observation"]
            messages = cmd("orchestration", "inbox", "--run", run, "--full")["messages"]
            if (
                watch.get("exactWorker")
                and watch.get("agentWait", {}).get("reason")
                == "agent-interactive-prompt"
                and any(
                    m["type"] == "escalation"
                    and m["from_handle"] == t
                    and m["run_id"] == run
                    and "needs a person" in m["body"]
                    for m in messages
                )
            ):
                break
            time.sleep(0.5)
        else:
            raise AssertionError("no matching human-only escalation")
        assert "Would you like to run the following command?" in screen()
        print(
            "PASS actual interactive approval and exact worker escalation. No permission answered."
        )
    l.shutdown()
