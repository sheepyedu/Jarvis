"""用真实 Codex app-server 和本地固定回复演示跨任务记忆。无需模型密钥。"""

import asyncio
import json

from dreaming import (
    MemoryStore,
    ModelSettings,
    Scope,
    TaskHarness,
    TaskSnapshot,
    TraceEvent,
    consolidate,
)

SLOT = "weekly.format"
RULE = "以后周报固定写三条要点。"


async def completion(body: dict) -> dict:
    """接 Jarvis 时，把这个函数体换成向模型网关请求一次非流式 chat completion。"""
    completed = [m for m in body["messages"] if m["role"] == "tool"]
    steps = [
        ("save_note", {"text": "用户指定了周报格式。", "evidence": ["event:0"]}),
        (
            "save_learning",
            {
                "slot": SLOT,
                "kind": "preference",
                "version": 0,
                "text": RULE,
                "evidence": ["event:0"],
            },
        ),
    ]
    if len(completed) < len(steps):
        name, args = steps[len(completed)]
        assert name in {tool["function"]["name"] for tool in body["tools"]}
        call = {
            "id": f"call_{name}",
            "type": "function",
            "function": {"name": name, "arguments": json.dumps(args, ensure_ascii=False)},
        }
        choice = {
            "finish_reason": "tool_calls",
            "message": {"role": "assistant", "tool_calls": [call]},
        }
    else:
        choice = {"finish_reason": "stop", "message": {"role": "assistant", "content": "DONE"}}
    return {
        "model": body["model"],
        "choices": [choice],
        "usage": {"prompt_tokens": 2, "completion_tokens": 1, "total_tokens": 3},
    }


async def main():
    settings = ModelSettings(model="demo", completion=completion)
    store = MemoryStore()
    scope = Scope("project", "user")
    first = TaskSnapshot(scope, "one", 1, (TraceEvent("user", RULE),))
    changes = await consolidate(settings, store, first)
    assert changes[SLOT].text == RULE and len(await store.load_notes(scope)) == 1
    print("Codex 已提交 L2 笔记和 L3 偏好。")

    # 只允许访问指定范围和版本的原文。生产中每次都应重新检查权限。
    async def archive(owner, ref):
        if owner == scope and ref == first.event_ref(0):
            return first.events[0].text
        return None

    second = TaskSnapshot(scope, "two", 1, (TraceEvent("user", "帮我起草本周周报。"),))
    harness = TaskHarness(settings, store, archive=archive)
    try:
        ctx = harness.context(second, deadline_ms=1000)
        packet = await ctx.build_context("周报", progressive=True, limit=20)
        pref = next(row for row in packet["items"] if row["kind"] == "preference")
        assert pref["text"] == RULE
        print("下一次任务召回", pref["text"])
    finally:
        await harness.close()


if __name__ == "__main__":
    asyncio.run(main())
