"""Exercise the packaged First Dream MCP directly using isolated, synthetic data."""

import argparse
import json
import os
import pathlib
import shutil
import subprocess
import tempfile
import uuid
import zipfile


def mcp_tempdir():
    # Keep all other test files in the caller's isolated profile. The signed
    # child resolves this one 0700 UUID directory via NSTemporaryDirectory.
    if os.uname().sysname == "Darwin":
        return subprocess.check_output(["/usr/bin/getconf", "DARWIN_USER_TEMP_DIR"], text=True).strip()
    return tempfile.gettempdir()


def check(t, app):
    (t / "profile").mkdir()
    (t / "connectors").mkdir()
    (t / "connectors" / "CONNECTORS.md").touch()
    env = dict(
        os.environ,
        HOME=str(t / "profile"),
        CFFIXED_USER_HOME=str(t / "profile"),
        JARVIS_PROJECT_ROOT=str(t),
        TMPDIR=mcp_tempdir(),
    )
    for phase in [False, True]:
        u = str(uuid.uuid4()).upper()
        local = pathlib.Path(env["TMPDIR"]) / ("Jarvis-Dream-" + u)
        local.mkdir(mode=0o700)
        try:
            cards = (
                [
                    {
                        "id": "m1",
                        "collection": "memory",
                        "label": "Alpha",
                        "body": "content",
                        "source": "knowledge",
                    },
                    {
                        "id": "m2",
                        "collection": "memory",
                        "label": "Alpha V2",
                        "body": "content",
                        "source": "knowledge",
                    },
                ]
                if phase
                else []
            )
            plan = {
                "review": phase,
                "written": [i["id"] for i in cards],
                "protected": [],
                "candidates": [{"left": "m1", "right": "m2", "clue": "similar"}]
                if phase
                else [],
                "batches": len(cards),
                "next": [],
            }
            contract = {
                "key": "test",
                "kind": "organize",
                "stage": "initial",
                "attempt": 1,
                "indexed": True,
                "plan": plan,
            }
            if phase:
                contract["inherited"] = {"e1": "origin"}
                (local / "draft.json").write_text(
                    json.dumps({"summary": "review", "edits": []})
                )
            (local / "contract.json").write_text(json.dumps(contract))
            (local / "corpus.json").write_text(json.dumps(cards))
            seq = [("tools/list", {})]
            if phase:
                seq.extend(
                    [
                        ("tools/call", {"name": a, "arguments": b})
                        for a, b in [
                            ("dream_complete", {"summary": "premature"}),
                            ("memory_review", {}),
                            (
                                "memory_decide",
                                {
                                    "decisions": [
                                        {
                                            "left": "m1",
                                            "right": "m2",
                                            "action": "merge",
                                            "body": "summary",
                                            "reason": "matching topic",
                                        }
                                    ]
                                },
                            ),
                            ("dream_complete", {"summary": "finished"}),
                        ]
                    ]
                )
            raw = "".join(
                json.dumps({"jsonrpc": "2.0", "id": i + 1, "method": m, "params": p})
                + "\n"
                for i, (m, p) in enumerate(seq)
            )
            res = subprocess.run(
                [str(app), "--dream-mcp", u],
                check=True,
                input=raw,
                text=True,
                capture_output=True,
                cwd=t,
                env=env,
                timeout=10,
            )
            assert res.returncode == 0, res.returncode
            replies = [json.loads(line)["result"] for line in res.stdout.splitlines()]
            # The real, non-interactive Codex client requests approval for
            # unclassified tools before they reach the MCP child.
            writes = {"dream_complete", "memory_create"}
            if phase:
                # This fixture contains existing memories but no existing todos.
                writes.update({"memory_decide", "memory_update", "todo_create", "dream_changes"})
            else:
                writes.add("memory_save")
            assert writes <= {tool["name"] for tool in replies[0]["tools"]}, replies[0]
            for tool in replies[0]["tools"]:
                hints = tool.get("annotations", {})
                if tool["name"] in writes:
                    assert hints.get("readOnlyHint") is False
                    assert hints.get("destructiveHint") is False
                    assert hints.get("openWorldHint") is False
                    assert hints.get("idempotentHint") is True
                else:
                    assert hints.get("readOnlyHint") is True, tool["name"]
            names = [v["name"] for v in replies[0]["tools"]]
            assert (
                len(names) == len(set(names))
                and ("memory_save" in names) != phase
                and ("memory_decide" in names) == phase
            )
            print("PASS packaged MCP tools", names)
            if phase:
                assert [r["isError"] for r in replies[1:]] == [
                    True,
                    False,
                    False,
                    False,
                ], replies[1:]
                answer = json.loads(
                    json.loads((local / "submitted.json").read_bytes())["text"]
                )
                assert answer["merges"][0]["keep"] == "m1" and answer["merges"][0][
                    "from"
                ] == ["m2"]
                print(
                    "PASS packaged review rejects premature close, reads saved cards, stages merge, seals receipt"
                )
            if phase:
                # Independent profile: many duplicates exceed the legacy 180-verdict ceiling.
                count = 181
                cards = [
                    {
                        "id": f"m{n}",
                        "collection": "memory",
                        "label": f"Entry {n}",
                        "body": "test",
                        "source": "knowledge",
                    }
                    for n in range(count * 2)
                ]
                plan.update(
                    written=[c["id"] for c in cards],
                    candidates=[
                        {
                            "left": f"m{2 * n}",
                            "right": f"m{2 * n + 1}",
                            "clue": "similar",
                        }
                        for n in range(count)
                    ],
                )
                (local / "corpus.json").write_text(json.dumps(cards))
                (local / "contract.json").write_text(json.dumps(contract))
                for f in (
                    "submitted.json",
                    "decisions.json",
                    "audit.json",
                    "staged.json",
                ):
                    (local / f).unlink(missing_ok=True)
                calls = []
                for offset in range(0, len(cards), 12):
                    calls.append(("memory_review", {"offset": offset}))
                for offset in range(0, count, 24):
                    calls.append(("memory_review", {"view": "pairs", "offset": offset}))
                    calls.append(
                        (
                            "memory_decide",
                            {
                                "decisions": [
                                    {
                                        "left": p["left"],
                                        "right": p["right"],
                                        "action": "separate",
                                        "reason": "different events",
                                    }
                                    for p in plan["candidates"][offset : offset + 24]
                                ]
                            },
                        )
                    )
                calls.append(("dream_complete", {"summary": "check"}))
                raw = "".join(
                    json.dumps(
                        {
                            "id": i + 1,
                            "method": "tools/call",
                            "jsonrpc": "2.0",
                            "params": {"name": m, "arguments": p},
                        }
                    )
                    + "\n"
                    for i, (m, p) in enumerate(calls)
                )
                res = subprocess.run(
                    [str(app), "--dream-mcp", u],
                    check=True,
                    input=raw,
                    text=True,
                    capture_output=True,
                    cwd=t,
                    env=env,
                    timeout=30,
                )
                assert res.returncode == 0, res.returncode
                replies = [
                    json.loads(line)["result"] for line in res.stdout.splitlines()
                ]
                assert len(replies) == len(calls) and not any(
                    r["isError"] for r in replies
                )
                answer = json.loads(
                    json.loads((local / "submitted.json").read_bytes())["text"]
                )
                assert len(answer["identityReview"]) == count and not answer.get(
                    "merges"
                )
                print(
                    "PASS packaged review, 362 cards in 31 pages and 181 decisions in 8 batches, no unintended merges"
                )
        finally:
            shutil.rmtree(local)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bundle", type=pathlib.Path, help="Path to built MemoraX Work.app")
    parser.add_argument(
        "--zip",
        type=pathlib.Path,
        help="Verify that the release zip contains the tested binary",
    )
    args = parser.parse_args()
    binary = args.bundle.resolve() / "Contents/MacOS/MemoraX Work"
    if args.zip:
        with zipfile.ZipFile(args.zip) as archive:
            assert (
                archive.read("MemoraX Work.app/Contents/MacOS/MemoraX Work") == binary.read_bytes()
            )
    with tempfile.TemporaryDirectory(prefix="jarvis-first-mcp-") as folder:
        check(pathlib.Path(folder), binary)
