"""Exercise the real Home send, cancellation, store, relaunch and replay boundary."""

import json
from uuid import uuid4

from e2e.ax_driver import Loopback

SCENARIO_ID = "07"
SCENARIO_NAME = "Chat cancellation, Unicode streaming and restart"
WORLD_PRESET = "daily-rich"


def _entries(ctx, chat):
    file = ctx.support / "desktop/desk-v1.json"
    if not file.is_file():
        return []
    if file.resolve() != file or file.stat().st_nlink != 1:
        raise ValueError("Unexpected chat store path")
    chats = json.loads(file.read_bytes())["chats"]
    return [
        (row["user"], row["text"])
        for thread in chats
        if thread["id"] == chat
        for row in thread["entries"]
    ]


def run(ctx):
    ctx.navigate("jarvis", "chat", newChat=True)
    ctx.expect_http("Idle cancellation refused", 409, ctx.cancel_chat)
    ctx.expect_http("No empty turn", 400, lambda: ctx.send_chat("  \n "))
    before = ctx.state()["chatCount"]
    nonce = uuid4().hex[:10]
    late = "CANCELLED-" + nonce
    ctx.set_agent_mode(script=[{"type": "wait", "delayMs": 4000}, late])
    response = ctx.send_chat("Cancel this sandbox turn.")
    cancelled = response["chatId"]
    ctx.check("First turn is pending", cancelled and response["pending"] == cancelled)
    ctx.expect_http(
        "Double-submit cannot start another chat",
        409,
        lambda: ctx.send_chat("duplicate", True),
    )
    ctx.check("Original chat still selected", ctx.state()["chatId"] == cancelled)
    ctx.cancel_chat()
    ctx.eventually(
        "Composer releases cancelled turn", lambda: ctx.state()["pending"] is None
    )
    prompt = "测试换行与中文\nSecond line " + nonce
    pieces = ["恢复成功 · ", "sandbox ", "🌏 ", nonce]
    ctx.set_agent_mode(script=pieces)
    submission = ctx.send_chat(prompt, True)
    chat = submission["chatId"]
    ctx.check(
        "Recovery runs in an independent chat",
        chat != cancelled and submission["pending"] == chat,
    )
    ctx.eventually("New turn completes", lambda: ctx.state()["pending"] is None, 20)
    expected = [(True, prompt), (False, "".join(pieces))]
    ctx.eventually(
        "Exact streamed reply saved once in order",
        lambda: _entries(ctx, chat) == expected,
    )
    state = ctx.state()
    ctx.check(
        "Assistant owns final entry",
        state["chatEntryCount"] == 2 and state["lastEntryRole"] == "assistant",
    )
    ctx.check(
        "No unrelated chat lost",
        state["chatCount"] >= before + 1 and not state["storageProblem"],
    )
    ctx.screenshot("01-recovered-chat", surface="main")
    old = ctx.app.token
    restored = ctx.restart()
    ctx.check("Restart rotates credentials", old != ctx.app.token)
    ctx.expect_http(
        "Expired control credential rejected",
        401,
        lambda: Loopback(ctx.app.url, old).json("/v1/sandbox/state"),
    )
    ctx.check(
        "No phantom pending request or lost chats",
        restored["pending"] is None
        and restored["chatCount"] == state["chatCount"]
        and not restored["storageProblem"],
    )
    ctx.check(
        "Restart retains both Unicode messages exactly", _entries(ctx, chat) == expected
    )
    ctx.check(
        "No duplicate user message or late reply",
        all(
            late not in text and "duplicate" not in text
            for _, text in _entries(ctx, cancelled)
        ),
    )
    return ctx.result()
