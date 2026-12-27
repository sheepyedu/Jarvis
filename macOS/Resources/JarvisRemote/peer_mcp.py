"""A single-group stdio MCP peer. No general RPC, filesystem or memory routes."""

import http.client
import json
import os
import re
import sys
from urllib.parse import urlsplit

ACTIONS = ("list", "send", "wait", "check")
TOOLS = {
    "jarvis_team": "List group members, send a task once with a request ID, check or wait for its receipt.",
    "doc_list": "List group bulletin boards.",
    "doc_read": "Read a board by target ID. Optional message is JSON with after.",
    "doc_update": "Update a board. Supply target, request and JSON message with section, base and body.",
    "doc_ack": "Acknowledge a board revision. Supply target, request and JSON message with through.",
}
ENV_KEYS = (
    "JARVIS_PEER_BRIDGE_URL",
    "JARVIS_PEER_TOKEN",
    "JARVIS_GROUP_ID",
    "JARVIS_SESSION_ID",
)


def scope(env):
    url, token, group, sid = (env[k] for k in ENV_KEYS)
    endpoint = urlsplit(url)
    if (
        endpoint.scheme != "http"
        or endpoint.hostname != "127.0.0.1"
        or not endpoint.port
        or endpoint.username is not None
        or endpoint.query
        or endpoint.fragment
        or not re.fullmatch(r"/[A-Za-z0-9_/-]*", endpoint.path or "/")
        or not all(re.fullmatch(r"[A-Za-z0-9_.:-]{1,200}", v) for v in (group, sid))
        or not token
        or not token.isascii()
        or not token.isprintable()
    ):
        raise ValueError("invalid_peer_scope")
    return endpoint, token, group, sid


def schema(name):
    props = {k: {"type": "string"} for k in ("target", "message", "request")}
    required = []
    if name == "jarvis_team":
        props["action"] = {"type": "string", "enum": list(ACTIONS)}
        required = ["action"]
    elif name != "doc_list":
        required = ["target"]
        if name != "doc_read":
            required.extend(["message", "request"])
    return {
        "type": "object",
        "properties": props,
        "required": required,
        "additionalProperties": False,
    }


def invoke(name, args, env):
    if name not in TOOLS or not isinstance(args, dict):
        raise ValueError("unknown_tool")
    spec = schema(name)
    if (
        set(args) - spec["properties"].keys()
        or not all(args.get(k) for k in spec["required"])
        or not all(isinstance(v, str) for v in args.values())
    ):
        raise ValueError("invalid_arguments")
    if name == "jarvis_team":
        action = args["action"]
        if (
            action not in ACTIONS
            or (action != "list" and not (args.get("target") and args.get("request")))
            or (action == "send" and not args.get("message"))
        ):
            raise ValueError("invalid_action")
    endpoint, token, group, sid = scope(env)
    body = json.dumps(
        {"group_id": group, "jarvis_session_id": sid, "tool": name, "arguments": args}
    ).encode()
    if len(body) > 1048576:
        raise ValueError("oversized_request")
    conn = http.client.HTTPConnection("127.0.0.1", endpoint.port, timeout=65)
    try:
        conn.request(
            "POST",
            endpoint.path or "/",
            body,
            {"Authorization": "Bearer " + token, "Content-Type": "application/json"},
        )
        response = conn.getresponse()
        if response.status != 200:
            raise ValueError("bridge_refused")
        return json.loads(response.read(1048577))
    finally:
        conn.close()


def handle(req, env):
    method = req["method"]
    if method == "initialize":
        return {
            "protocolVersion": req.get("params", {}).get(
                "protocolVersion", "2024-11-05"
            ),
            "capabilities": {"tools": {}},
            "serverInfo": {"name": "jarvis_peer", "version": "1.02"},
        }
    if method == "ping":
        return {}
    if method == "tools/list":
        return {
            "tools": [
                {"name": k, "description": v, "inputSchema": schema(k)}
                for k, v in TOOLS.items()
            ]
        }
    if method == "tools/call":
        p = req["params"]
        value = invoke(p["name"], p.get("arguments", {}), env)
        return {
            "content": [{"type": "text", "text": json.dumps(value, ensure_ascii=False)}]
        }
    raise ValueError("unknown_method")


def main():
    for line in sys.stdin.buffer:
        reply = {"jsonrpc": "2.0", "id": None}
        try:
            req = json.loads(line)
            if "id" not in req:
                continue
            reply["id"] = req["id"]
            reply["result"] = handle(req, os.environ)
        except Exception:  # noqa: BLE001 - never echo bridge errors or secrets
            reply["error"] = {
                "code": -32602,
                "message": "Peer request refused or bridge unavailable",
            }
        print(json.dumps(reply), flush=True)


if __name__ == "__main__":
    main()
