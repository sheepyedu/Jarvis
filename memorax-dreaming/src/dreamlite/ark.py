"""One Ark conversation per operation. Reasoning stays in this stack frame."""

import asyncio
import json
import os

import httpx

from .store import pack, require

MODEL = "deepseek-v4-1-flash-261214"
BASE = "https://ark.cn-beijing.volces.com/api"
PROMPTS = ()


class Ark:
    def fork(self, events):
        return Ark(events, self.enabled, self.hybrid)

    def __init__(self, events, enabled, hybrid=False):
        self.events, self.enabled = events, enabled
        self.hybrid = hybrid
        self.plan_effort = "low"
        self.meter = None
        self.guard = None
        require(
            os.getenv("ARK_MODEL", MODEL) == MODEL
            and os.getenv("ARK_BASE_URL", BASE).rstrip("/") == BASE
        )

    async def complete(self, role, instructions, data, schemas=(), call=None, limit=0):
        messages = [
            {"role": "system", "content": instructions},
            {"role": "user", "content": pack(data)},
        ]
        enabled = self.enabled and not (self.hybrid and role == "plan")
        budget = 16384 if role in ("write", "plan", "follow") else 8192
        count = 0
        async with httpx.AsyncClient(timeout=httpx.Timeout(240, connect=20)) as client:
            for _ in range(limit + 4):
                request = {
                    "model": MODEL,
                    "temperature": 0,
                    "thinking": {"type": "enabled" if enabled else "disabled"},
                    "messages": messages,
                    "max_tokens": budget,
                }
                if enabled:
                    request["reasoning_effort"] = (
                        self.plan_effort if role == "plan" else "high"
                    )
                if count < limit and schemas:
                    request["tools"] = [
                        {"type": "function", "function": s} for s in schemas
                    ]
                for attempt in range(5):
                    if self.guard:
                        self.guard()
                    if self.meter:
                        self.meter.debit(role, pack(request))
                    try:
                        response = await client.post(
                            BASE + "/v3/chat/completions",
                            json=request,
                            headers={
                                "Authorization": "Bearer " + os.environ["ARK_API_KEY"]
                            },
                        )
                        status = response.status_code
                    except httpx.TransportError:
                        status = 0
                    if status == 200:
                        break
                    self.events.append({"role": role, "http": status, "failures": 1})
                    if status not in (0, 429, 500, 502, 503, 504):
                        raise RuntimeError("API rejected request")
                    await asyncio.sleep(2**attempt)
                else:
                    raise RuntimeError("API unavailable")
                result = response.json()
                require(result["model"] == MODEL)
                u = result["usage"]
                cache = u["prompt_tokens_details"]["cached_tokens"]
                choice = result["choices"][0]
                finish = choice["finish_reason"]
                message = choice["message"]
                event = {
                    "role": role,
                    "thinking": enabled,
                    "effort": request.get("reasoning_effort"),
                    "uncached": u["prompt_tokens"] - cache,
                    "cached": cache,
                    "output": u["completion_tokens"],
                    "reasoning": u.get("completion_tokens_details", {}).get(
                        "reasoning_tokens", 0
                    ),
                    "finish": finish,
                    "rounds": 1,
                    "tools": 0,
                    "failures": 0,
                    "truncated": int(finish == "length"),
                    "thinking_messages": int(bool(message.get("reasoning_content"))),
                    "replayed": sum(bool(m.get("reasoning_content")) for m in messages),
                }
                self.events.append(event)
                if finish == "length" and budget < 32768:
                    budget *= 2
                    continue
                if finish == "stop" and not message.get("tool_calls"):
                    answer = message.get("content") or ""
                    if answer.strip() and "<｜DSML｜" not in answer:
                        return answer
                    break
                if finish != "tool_calls" or "tools" not in request:
                    break
                # Preserve the exact assistant message, including reasoning_content.
                messages.append(message)
                for c in message["tool_calls"]:
                    fn = c["function"]
                    try:
                        if count >= limit:
                            value = {"error": "Limit reached"}
                        else:
                            count += 1
                            event["tools"] += 1
                            value = call(fn["name"], json.loads(fn["arguments"]))
                    except (ValueError, KeyError, TypeError):
                        value = {"error": "Invalid tool arguments"}
                    event["failures"] += int("error" in value)
                    messages.append(
                        {
                            "role": "tool",
                            "tool_call_id": c["id"],
                            "content": pack(value),
                        }
                    )
        raise RuntimeError("Incomplete generation")
