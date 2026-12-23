"""Real temporary ORCA and isolated Codex CLI with a loopback-only synthetic model.
No login, existing threads or API keys. A fixed response stream never requests a tool.
"""

import importlib.util
import json
import re
import shutil
import subprocess
import sys
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

spec = importlib.util.spec_from_file_location(
    "isolated", Path(__file__).with_name("check-orca-isolated.py")
)
qa = importlib.util.module_from_spec(spec)
spec.loader.exec_module(qa)


class Synthetic(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(b'{"data":[],"models":[]}')

    def do_POST(self):
        try:
            self.respond()
        except (BrokenPipeError, ConnectionResetError):
            print("Synthetic stream was closed during a steer or stop")

    def respond(self):
        if self.path != "/v1/responses":
            self.send_error(404)
            return
        wire = self.rfile.read(int(self.headers["Content-Length"]))
        print("fixture request bytes", len(wire), flush=True)
        token = re.findall(rb"(?:JVR-[a-fA-F0-9-]+|QA49-[A-Za-z0-9]+)", wire)
        answer = "local fixture output" + ("\n" + token[-1].decode() if token else "")
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        turn = "resp_" + uuid.uuid4().hex
        part = {
            "type": "message",
            "role": "assistant",
            "id": "msg_" + uuid.uuid4().hex,
            "status": "completed",
            "content": [{"type": "output_text", "text": answer, "annotations": []}],
        }

        def emit(name, **kwargs):
            event = "response." + name
            data = json.dumps({"type": event, **kwargs})
            self.wfile.write(("event: " + event + "\ndata: " + data + "\n\n").encode())
            self.wfile.flush()

        emit(
            "created",
            response={
                "id": turn,
                "object": "response",
                "status": "in_progress",
                "output": [],
            },
        )
        # Hold just one reply long enough to exercise queue vs steer.
        delay = 4 if token and token[-1].startswith(b"QA49-hold") else 0.3
        if b"J53Hold" in wire and b"J53Guide" not in wire:
            delay = 4
        time.sleep(delay)
        emit(
            "output_item.added",
            output_index=0,
            item={**part, "content": [], "status": "in_progress"},
        )
        emit(
            "output_text.delta",
            item_id=part["id"],
            output_index=0,
            content_index=0,
            delta=answer,
        )
        emit("output_item.done", output_index=0, item=part)
        emit(
            "completed",
            response={
                "id": turn,
                "object": "response",
                "output": [part],
                "status": "completed",
                "usage": {"input_tokens": 25, "output_tokens": 10, "total_tokens": 35},
            },
        )


def prepare(listener, profile):
    def setup(env, project, fake):
        profile.update(env)
        profile["JARVIS_WORK_FIXTURE"] = str(project.parent)
        shutil.copyfile(
            Path(__file__).resolve().parents[1] / "Resources/JarvisID/runtime.py",
            project.parent / "runtime.py",
        )
        config = fake / ".codex"
        config.mkdir()
        env["CODEX_HOME"] = str(config)
        env["OPENAI_BASE_URL"] = f"http://127.0.0.1:{listener.server_port}/v1"
        (config / "config.toml").write_text(f"""model_provider = "local_test"
model = "gpt-6.3-astra"
cli_auth_credentials_store = "file"
check_for_update_on_startup = false
approval_policy = "never"
sandbox_mode = "read-only"
[projects."{project}"]
trust_level = "trusted"
[model_providers.local_test]
name = "Local deterministic test"
base_url = "{env["OPENAI_BASE_URL"]}"
wire_api = "responses"
requires_openai_auth = false
supports_websockets = false
""")

    return setup


def main():
    with ThreadingHTTPServer(("127.0.0.1", 0), Synthetic) as listener:
        threading.Thread(target=listener.serve_forever, daemon=True).start()
        profile = {}
        setup = prepare(listener, profile)
        with qa.server(setup) as (invoke, _rule, project):

            def via(*args):
                reply = invoke(
                    qa.APP, "--jarvis-id", "orca", *args, "--environment", "local"
                )
                print(
                    args[:2],
                    reply["ok"],
                    list(reply.get("result", {})),
                    reply.get("error", {}).get("code"),
                    flush=True,
                )
                assert reply["ok"]
                return reply["result"]

            tree = invoke(
                qa.ORCA, "worktree", "list", "--environment", "local", "--json"
            )["result"]["worktrees"]
            target = next(
                item for item in tree if Path(item["path"]).resolve() == project
            )
            selector = "id:" + target["id"]
            assert via("agent", "list")["agents"] == []
            agents = via("agent", "installed")["agents"]
            assert "codex" in json.dumps(agents)

            def launch(label):
                result = via(
                    "agent",
                    "launch",
                    "--agent",
                    "codex",
                    "--worktree",
                    selector,
                    "--surface",
                    "chat",
                    "--prompt",
                    label,
                )
                assert result["outcome"]["kind"] == "structured"
                return "orca_session_id:" + result["outcome"]["sessionId"]

            def read(sid):
                chat = via("agent", "read", sid, "--limit", "60")
                assert (
                    chat["kind"] == "chat"
                    and "orca_session_id:" + chat["orcaSessionId"] == sid
                )
                return chat["entries"]

            def expect(sid, nonce):
                for _ in range(10):
                    items = read(sid)
                    if any(
                        r.get("role") == "assistant"
                        and r.get("text", "").endswith(nonce)
                        for r in items
                    ):
                        return items
                    time.sleep(0.35)
                raise AssertionError("Missing fixture output")

            def send(sid, nonce, now=False):
                reply = via(
                    "agent",
                    "send",
                    "--id",
                    sid,
                    "--text=" + nonce,
                    *(["--now"] if now else []),
                )
                print("delivery", reply["receipt"]["delivery"])
                assert (
                    reply["status"] == "accepted"
                    and "orca_session_id:" + reply["receipt"]["orcaSessionId"] == sid
                )
                return reply["receipt"]["requestId"]

            def wait(ticket):
                done = via("agent", "wait", ticket, "--timeout", "10")
                print(
                    "completion", done["status"], done.get("turn"), done.get("outcome")
                )
                assert (
                    done.get("requestId") == ticket
                    and "orca_session_id:" + done["orcaSessionId"] == a
                )
                assert done["status"] == "done" and done["outcome"] == "success"
                return done

            a = launch("QA49-one")
            b = launch("QA49-two")
            assert a != b
            expect(a, "QA49-one")
            before = expect(b, "QA49-two")
            if len(sys.argv) > 2:
                probe = Path(sys.argv[2]).resolve(strict=True)
                assert probe.name == "Probe" and "orca-bridge" in probe.parts
                subprocess.run(
                    [probe, a, b, "QA49-one", "QA49-two"],
                    env=profile,
                    cwd=project,
                    check=True,
                    timeout=100,
                )
            current = via("agent", "show", "--id", a)
            assert (
                "orca_session_id:" + current["orcaSessionId"] == a
                and current["kind"] == "chat"
            )
            models = via("agent", "models", "--agent", "codex", "--worktree", selector)
            assert "codex" in json.dumps(models)
            first = send(a, "QA49-hold1")
            queued = send(a, "QA49-next")
            timeout = via("agent", "wait", queued, "--timeout", "1")
            print("timeout keys", list(timeout))
            assert (
                timeout["status"] == "timed_out"
                and timeout["requestId"] == queued
                and "orca_session_id:" + timeout["orcaSessionId"] == a
            )
            assert wait(first)["turn"] == "own"
            assert wait(queued)["turn"] == "own"
            replay = via(
                "agent",
                "send",
                "--id",
                a,
                "--text=QA49-next",
                "--retry-request",
                queued,
            )
            assert replay["receipt"]["requestId"] == queued
            expect(a, "QA49-next")
            assert read(b) == before
            print(
                "PASS real Orca structured chat, queue, wait, read and second chat unchanged"
            )
            start = send(a, "QA49-hold2")
            steer = send(a, "QA49-steer", True)
            assert wait(start)["turn"] == "shared"
            assert wait(steer)["turn"] == "shared"
            items = read(a)
            assert sum(row.get("text") == "QA49-next" for row in items) == 1
            assert any(
                "QA49-steer" in r.get("text", "") and r["role"] == "assistant"
                for r in items
            )
            assert read(b) == before
            print("PASS shared chat steering and isolated control")
            assert len(via("agent", "list")["agents"]) == (3 if len(sys.argv)>2 else 2)
            terminal = invoke(
                qa.ORCA,
                "terminal",
                "create",
                "--environment",
                "local",
                "--worktree",
                selector,
                "--command",
                "/bin/sleep 100",
                "--title",
                "Synthetic control",
                "--json",
            )
            coordinator = terminal["result"]["terminal"]["handle"]

            def control(op, *args):
                return via("orchestration", op, *args, "--from", coordinator)

            run = control("run-create", "--objective", "local echo lifecycle")["runId"]
            worker = control(
                "worker-start",
                "--spec",
                "QA49-holdworker",
                "--terminal",
                "structured-agent-session-" + b.split(":")[1],
                "--keep-open",
                "--timeout-ms",
                "10000",
            )
            assert (
                worker["runId"] == run
                and worker["state"] == "ready"
                and worker["terminal"] == b
            )
            attempt = worker.get("dispatchId") or worker["dispatch"]["id"]

            def inspect(command, attempt):
                response = invoke(
                    qa.APP,
                    "--jarvis-id",
                    "orca",
                    "orchestration",
                    command,
                    "--dispatch",
                    attempt,
                    "--environment",
                    "local",
                )
                obj = response.get("result", {})
                print(
                    command,
                    response["ok"],
                    {
                        k: obj.get(k)
                        for k in (
                            "state",
                            "stage",
                            "reason",
                            "processAction",
                            "lastError",
                            "alreadySettled",
                        )
                        if k in obj
                    },
                    response.get("error", {}).get("code"),
                )
                return response

            for command in ["worker-show", "brief", "worker-read", "worker-keep-open"]:
                response = inspect(command, attempt)
                assert response["ok"] and response["result"]["dispatchId"] == attempt
            query = control("dispatch-show", "--task", worker["taskId"])
            assert attempt in json.dumps(query)
            print(
                "PASS supervised worker on a preexisting structured session and task linkage"
            )
            stopped = inspect("worker-stop", attempt)
            assert (
                stopped["result"]["state"] == "stop_unknown"
                and stopped["result"]["processAction"] == "none"
            )
            checked = inspect("worker-show", attempt)
            assert checked["result"]["state"] == "stop_unknown"
            released = inspect("worker-release", attempt)
            assert (
                not released.get("ok")
                and released.get("error", {}).get("code") == "dispatch_inactive"
            )
            abandoned = inspect("worker-abandon", attempt)
            assert abandoned["ok"] and abandoned["result"]["state"] == "abandoned"
            print(
                "PASS checked exact status on borrowed worker, no termination inferred"
            )
            own = control(
                "worker-start",
                "--spec",
                "QA49-owned",
                "--agent",
                "codex",
                "--worktree",
                selector,
                "--keep-open",
                "--timeout-ms",
                "10000",
            )
            print("owned", {k: own.get(k) for k in ("mode", "state", "terminal")})
            own_id = own["dispatchId"]
            inspect("worker-show", own_id)
            time.sleep(1.5)

            def worker(op, *args):
                result = invoke(
                    qa.APP,
                    "--jarvis-id",
                    "orca",
                    "orchestration",
                    op,
                    "--from",
                    own["terminal"],
                    "--run",
                    run,
                    *args,
                    "--environment",
                    "local",
                )
                print(
                    "worker command",
                    op,
                    result["ok"],
                    result.get("error", {}).get("code"),
                    list(result.get("result", {})),
                )
                return result

            assert (
                worker("task-update", "--note", "passive")["result"]["note"]
                == "passive"
            )
            pending = worker("ask", "--question", "Is sample complete?")
            assert pending.get("ok")
            if pending.get("ok"):
                assert "Is sample complete?" in json.dumps(
                    via("orchestration", "inbox", "--terminal", "run:" + run, "--full")
                )
            done = worker(
                "send",
                "--type",
                "worker_done",
                "--outcome",
                "succeeded",
                "--subject",
                "fixture",
                "--body",
                "synthetic",
                "--task-id",
                own["taskId"],
                "--dispatch-id",
                own_id,
            )
            settled = inspect("worker-show", own_id)
            released = inspect("worker-release", own_id)
            assert done["ok"] and done["result"]["messageId"]
            assert settled["ok"] and settled["result"]["state"] == "succeeded"
            assert released["ok"] and released["result"]["state"] == "released"
            print(
                "PASS native supervised receiver, passive progress, question, completion and release"
            )
            staged = control("task-create", "--spec", "QA49-draft")
            dry = control(
                "dispatch",
                "--task",
                staged["taskId"],
                "--to",
                "structured-agent-session-" + a.split(":")[1],
                "--dry-run",
            )
            assert dry["dryRun"] and not dry["injected"]
            print("PASS dispatch preview without execution")
            commit = control(
                "dispatch",
                "--task",
                staged["taskId"],
                "--to",
                "structured-agent-session-" + a.split(":")[1],
                "--return-preamble",
            )
            assert not commit.get("injected") and not commit.get("dryRun")
            linked = control("dispatch-show", "--task", staged["taskId"])
            assert staged["taskId"] in json.dumps(linked)
            print("PASS real dispatch record and retrieval without forced input")
            cancel = control(
                "worker-start",
                "--spec",
                "QA49-holdcancel",
                "--agent",
                "codex",
                "--worktree",
                selector,
                "--keep-open",
                "--timeout-ms",
                "10000",
            )
            assert cancel["state"] == "ready"
            stop = inspect("worker-stop", cancel["dispatchId"])
            print(
                "owned stop",
                stop["result"].get("state"),
                stop["result"].get("processAction"),
            )
            assert stop["result"]["dispatchId"] == cancel["dispatchId"]
            assert stop["result"].get("processAction") == "closed_agent_terminal"
            assert stop["result"]["state"] in ("stopped", "cancelled", "stop_unknown")
            after = via("agent", "list")["agents"]
            ids = {
                "orca_session_id:" + x["orcaSessionId"]
                for x in after
                if x.get("orcaSessionId")
            }
            assert (
                a in ids
                and b in ids
                and not any(
                    x.get("terminal") == cancel["terminal"]
                    and x.get("state") == "working"
                    for x in after
                )
            )
            print("PASS supervised worker shutdown issued for its own terminal only")
            for cmd in ("deny", "approve"):
                invalid = invoke(
                    qa.APP,
                    "--jarvis-id",
                    "orca",
                    "orchestration",
                    cmd,
                    "--dispatch",
                    own_id,
                    "--prompt",
                    "no_such_prompt",
                    "--reason",
                    "synthetic rejected stale prompt",
                    "--from",
                    coordinator,
                    "--environment",
                    "local",
                )
                assert invalid.get("ok") is False
                print(
                    "PASS stale permission rejected",
                    cmd,
                    invalid.get("error", {}).get("code"),
                )
            assert via("agent", "list")["agents"]
            # This isolated status was matched to a process group and temp root before any mutation.
            via("orchestration", "reset", "--messages")
            assert not via("orchestration", "inbox", "--run", run)["messages"]
            assert control("task-list")["tasks"]
            print("PASS temporary run messages reset without losing tasks")
        listener.shutdown()


if __name__ == "__main__":
    main()
