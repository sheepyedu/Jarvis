"""Translate Codex Responses traffic to the configured Ark chat model.

Codex executes the native shell. Only the worker talks to Ark. Neither the
worker environment nor provider credentials belong in the research workspace.
"""

from __future__ import annotations

import asyncio
import json
import logging
import secrets
import time
from contextlib import asynccontextmanager
from uuid import uuid4

import httpx
from aiohttp import web

logger = logging.getLogger(__name__)


def pack(value):
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"))


def _text(value):
    if isinstance(value, str):
        return value
    return "\n".join(part["text"] for part in value)


def _events(model, message, usage):
    """One non-streaming upstream completion becomes one Codex SSE stream."""
    rid = "resp_" + uuid4().hex
    items: list[dict] = []
    if message.get("content"):
        items.append(
            {
                "type": "message",
                "id": rid + "_msg",
                "role": "assistant",
                "status": "completed",
                "content": [{"type": "output_text", "text": message["content"], "annotations": []}],
            }
        )
    for i, call in enumerate(message.get("tool_calls") or []):
        items.append(
            dict(
                type="function_call",
                id=f"{rid}_{i}",
                call_id=call["id"],
                status="completed",
                **{k: call["function"][k] for k in ("name", "arguments")},
            )
        )
    response = {
        "id": rid,
        "object": "response",
        "created_at": int(time.time()),
        "model": model,
        "status": "in_progress",
        "output": [],
        "usage": None,
        "error": None,
    }
    events: list[dict] = []

    def add(kind, **values):
        events.append(dict(type="response." + kind, sequence_number=len(events), **values))

    add("created", response=response)
    add("in_progress", response=response)
    for i, item in enumerate(items):
        pos = {"output_index": i, "item_id": item["id"]}
        partial = dict(item, status="in_progress")
        if item["type"] == "message":
            partial["content"] = []
            add("output_item.added", output_index=i, item=partial)
            part = item["content"][0]
            add("content_part.added", **pos, content_index=0, part=dict(part, text=""))
            add("output_text.delta", **pos, content_index=0, delta=part["text"], logprobs=[])
            add("output_text.done", **pos, content_index=0, text=part["text"], logprobs=[])
            add("content_part.done", **pos, content_index=0, part=part)
        else:
            partial["arguments"] = ""
            add("output_item.added", output_index=i, item=partial)
            add("function_call_arguments.delta", **pos, delta=item["arguments"])
            add("function_call_arguments.done", **pos, arguments=item["arguments"])
        add("output_item.done", output_index=i, item=item)
    counts = {
        "input_tokens": usage["prompt_tokens"],
        "output_tokens": usage["completion_tokens"],
        "total_tokens": usage["total_tokens"],
        "input_tokens_details": {"cached_tokens": 0},
        "output_tokens_details": {"reasoning_tokens": 0},
    }
    add("completed", response=dict(response, status="completed", output=items, usage=counts))
    return "".join(f"event: {e['type']}\ndata: {pack(e)}\n\n" for e in events)


class SeedBridge:
    def __init__(self, settings, session, prompt, instructions):
        self.settings = settings
        self.session = session
        self.prompt = prompt
        self.instructions = instructions
        self.token = secrets.token_hex(32)
        self.calls = 0
        self.tokens = 0
        self.shell = {}
        self.failure = None

    def project(self, req):
        if req["model"] != self.settings.model or req.get("previous_response_id"):
            raise ValueError("Unexpected Codex model or partial transcript")
        native = [
            t
            for t in req["tools"]
            if t["type"] == "function"
            and t["name"] in ("shell", "shell_command", "exec_command", "write_stdin")
        ]
        if not self.session.allow_shell or self.session.shell_image:
            native = []  # Task sessions and container mode never expose native execution.
        elif len([t for t in native if t["name"] != "write_stdin"]) != 1:
            raise ValueError("Codex native shell unavailable")
        tools = [
            {
                "type": "function",
                "function": {k: t[k] for k in ("name", "description", "parameters")},
            }
            for t in native
        ]
        tools.extend(
            {
                "type": "function",
                "function": {
                    "name": t["name"],
                    "description": t["description"],
                    "parameters": t["inputSchema"],
                },
            }
            for t in self.session.specs
            if (t["name"] != "read_trace" or self.session.trace_remaining != 0)
            and (not self.session.advice_first or t["name"] == "propose_context")
        )
        items = req["input"]
        start = next(
            i
            for i, x in enumerate(items)
            if x.get("role") == "user" and self.prompt in _text(x["content"])
        )
        messages = [
            {"role": "system", "content": self.instructions},
            {"role": "user", "content": self.prompt},
        ]
        names = {}
        for item in items[start + 1 :]:
            kind = item.get("type", "message")
            if kind == "message":
                if item["role"] in ("assistant", "user"):
                    messages.append({"role": item["role"], "content": _text(item["content"])})
            elif kind == "function_call":
                if "tool_calls" not in messages[-1]:
                    messages.append({"role": "assistant", "content": None, "tool_calls": []})
                names[item["call_id"]] = item["name"]
                messages[-1]["tool_calls"].append(
                    {
                        "id": item["call_id"],
                        "type": "function",
                        "function": {"name": item["name"], "arguments": item["arguments"]},
                    }
                )
            elif kind == "function_call_output":
                cid = item["call_id"]
                value = _text(item["output"])
                if names[cid] in {t["name"] for t in native}:
                    if cid not in self.shell:
                        self.shell[cid] = self.session.observe_shell(value)
                    value = self.shell[cid]
                messages.append({"role": "tool", "tool_call_id": cid, "content": value})
            elif kind != "reasoning":
                raise ValueError("Unsupported Codex input")
        body = {
            "model": self.settings.model,
            "messages": messages,
            "temperature": 0,
            "thinking": {"type": "disabled"},
            "max_tokens": 12288,
        }
        if self.calls < self.session.limit:
            body.update(tools=tools, tool_choice="auto")
        else:
            messages.append(
                {
                    "role": "user",
                    "content": "The tool budget is exhausted. Deliver your final report now. Begin with DONE.",
                }
            )
        return body

    async def generate(self, body):
        if self.settings.completion is not None:
            return await self.settings.completion(body)
        base = self.settings.base_url
        headers = {"Authorization": "Bearer " + self.settings.api_key.get_secret_value()}
        for attempt in range(5):
            try:
                self.settings.record(request=attempt + 1)
                if self.settings.authorize:
                    self.settings.authorize()
                response = await self.client.post(
                    base + "/v3/chat/completions", headers=headers, json=body
                )
                self.settings.record(status=response.status_code)
                if response.status_code == 200:
                    return response.json()
                if response.status_code not in (429, 500, 502, 503, 504):
                    raise RuntimeError(f"Dreaming model HTTP {response.status_code}")
            except httpx.TransportError:
                pass
            await asyncio.sleep(2**attempt)
        raise RuntimeError(
            "Dreaming model retries exhausted (429)"
            if "response" in locals() and response.status_code == 429
            else "Dreaming model transport timeout"
        )

    async def handle(self, request):
        if not secrets.compare_digest(
            request.headers.get("Authorization", "").encode(), ("Bearer " + self.token).encode()
        ):
            raise web.HTTPForbidden()
        if request.method == "GET":
            return web.json_response(
                {"object": "list", "data": [{"id": self.settings.model, "object": "model"}]}
            )
        try:
            # Shell receipts can require a scan over the full library.
            # Keep the job lease heartbeat responsive while checking them.
            body = await asyncio.to_thread(self.project, await request.json())
            result = await self.generate(body)
            choice = result["choices"][0]
            if result["model"] != self.settings.model or choice["finish_reason"] not in (
                "stop",
                "tool_calls",
            ):
                raise RuntimeError("Incomplete or mismatched Dreaming model response")
            message = choice["message"]
            calls = message.get("tool_calls") or []
            if calls and self.calls >= self.session.limit:
                # A provider may emit calls despite receiving no tools on the final turn.
                # Never forward them to Codex or run tools beyond the host budget.
                self.session.limit_stop = True
                message = {
                    "content": "Host stopped the run at the tool limit. Extra calls discarded."
                }
                logger.warning("Dreaming discarded tool requests after budget exhaustion")
            elif calls:
                allowed = {t["function"]["name"] for t in body.get("tools", [])}
                if any(c["function"]["name"] not in allowed for c in calls):
                    raise ValueError("Tool outside Dreaming tool set")
                message["tool_calls"] = calls[: self.session.limit - self.calls]
                self.calls += len(message["tool_calls"])
            self.tokens += result["usage"]["total_tokens"]
            self.settings.record(
                tokens=self.tokens,
                input=result["usage"]["prompt_tokens"],
                output=result["usage"]["completion_tokens"],
                model=result["model"],
                finish=choice["finish_reason"],
            )
            return web.Response(
                text=_events(self.settings.model, message, result["usage"]),
                content_type="text/event-stream",
            )
        except Exception as error:  # noqa: BLE001 - never expose provider data to Codex
            self.failure = error
            logger.warning("Dreaming Codex bridge failed (%s)", type(error).__name__)
            raise web.HTTPBadRequest(text="Dreaming bridge error") from None

    @asynccontextmanager
    async def serve(self):
        app = web.Application(client_max_size=8_000_000)
        app.router.add_post("/v1/responses", self.handle)
        app.router.add_get("/v1/models", self.handle)
        runner = web.AppRunner(app, access_log=None, shutdown_timeout=2)
        async with httpx.AsyncClient(timeout=httpx.Timeout(180, connect=15)) as self.client:
            await runner.setup()
            try:
                await web.TCPSite(runner, "127.0.0.1", 0).start()
                yield f"http://127.0.0.1:{runner.addresses[0][1]}/v1"
            finally:
                await runner.cleanup()
