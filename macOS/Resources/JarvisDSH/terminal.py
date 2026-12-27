"""Small terminal UI for a native DSH ACP session. No credentials or conversation files."""
import argparse
import json
import os
import re
import select
import subprocess
import sys
import tempfile
import time


class ProtocolError(Exception):
    pass


def clean(text):
    return "".join(ch for ch in str(text) if ch in "\t\n" or ch.isprintable())


def request_error(method, error):
    # DSH wraps multiple failures in -32603. Never print the payload, which
    # can include a private path, endpoint or rejected credential.
    text = json.dumps(error, ensure_ascii=False)[:12288].lower().replace("_", " ")

    def has(*markers):
        return any(marker in text for marker in markers)

    if method == "session/new" and has("cannot resolve", "invalid cwd", "not a directory",
                                       "permission denied", "no such file", "eacces", "eperm", "workspace root"):
        return "DSH cannot open the workspace. Check folder access or select another folder in Work."
    if has("authentication", "unauthorized", "api key", "login required", "invalid token", "token expired",
           "invalid credentials", "认证失败", "密钥无效", "未登录") or re.search(r"\b401\b", text):
        return ("DSH authentication failed. Check your DSH login or API key. "
                "To change provider, use /new, /models, then /model provider/model.")
    if has("quota", "rate limit", "insufficient balance", "余额不足", "限流") or re.search(r"\b(402|429)\b", text):
        return "DSH provider quota or rate limit reached. Check billing or try later."
    if has("econnrefused", "econnreset", "enotfound", "etimedout", "fetch failed", "network error",
           "connection refused", "connection failed", "gateway timeout", "connection error", "连接失败"):
        return "DSH could not reach the selected provider. Check the provider and network."
    if has("permission denied", "forbidden", "access denied") or re.search(r"\b403\b", text):
        return "DSH access denied. Check the selected provider and permissions."
    if has("unknown model", "no such model", "model not found", "invalid model", "provider not found",
           "model is not available", "模型不存在"):
        return "DSH model unavailable. Use /new and /models to check available providers."
    return "DSH request failed. Check the selected provider, login and permissions."


class Terminal:
    def __init__(self, options):
        self.patch = tempfile.TemporaryDirectory(prefix="Jarvis-DSH-pty-")
        path = os.path.join(self.patch.name, "scope.yml")
        approval = "never" if options.permission == "danger-full-access" else "ask"
        with open(path, "x", encoding="utf-8") as config:
            config.write("- id: sandbox-policy\n  config:\n    mode: " + options.permission +
                         "\n    workspaceRoot: !!js process.cwd()\n- id: approval\n  config:\n    policy: " + approval + "\n")
        self.process = subprocess.Popen(
            [options.cli, "acp", "--patch", path], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL, start_new_session=True, bufsize=0,
        )
        self.data = bytearray()
        self.sequence = 0
        self.session = None
        self.model = options.model
        self.effort = options.effort
        self.config = []
        self.ready = False
        self.submitted = False
        try:
            self.request("initialize", {
                "protocolVersion": 1, "clientCapabilities": {},
                "clientInfo": {"name": "JarvisTerminal", "version": "1"},
            })
            # DSH ACKs init before publishing its dynamically configured providers.
            time.sleep(0.55)
        except BaseException:
            self.stop()
            raise

    def write(self, **msg):
        raw = json.dumps(dict(msg, jsonrpc="2.0")).encode() + b"\n"
        while raw:
            n = self.process.stdin.write(raw)
            if not n:
                raise BrokenPipeError()
            raw = raw[n:]

    def read(self, deadline=None):
        while b"\n" not in self.data:
            if len(self.data) > 16 * 1024 * 1024:
                raise ProtocolError("ACP frame too large")
            if deadline is not None:
                left = deadline - time.monotonic()
                if left <= 0 or not select.select([self.process.stdout], [], [], left)[0]:
                    raise ProtocolError("No response from DSH. Use /new to retry.")
            chunk = os.read(self.process.stdout.fileno(), 65536)
            if not chunk:
                raise BrokenPipeError()
            self.data.extend(chunk)
        packet, _, rest = self.data.partition(b"\n")
        self.data[:] = rest
        return json.loads(packet)

    def request(self, method, params):
        self.sequence += 1
        number = self.sequence
        self.write(id=number, method=method, params=params)
        cancelling = False
        deadline = None if method == "session/prompt" else time.monotonic() + 25
        while True:
            try:
                event = self.read(deadline)
            except KeyboardInterrupt:
                if method != "session/prompt" or cancelling:
                    raise
                self.write(method="session/cancel", params={"sessionId": self.session})
                print("\nStopping…")
                cancelling = True
                deadline = time.monotonic() + 15
                continue
            if "method" in event:
                if "id" in event:
                    if event["method"] == "session/request_permission":
                        self.write(id=event["id"], result={"outcome": {"outcome": "cancelled"}})
                        print("\n[Permission request declined. Review access before restarting.]")
                    else:
                        self.write(id=event["id"], error={"code": -32601, "message": "Unsupported request"})
                elif event["method"] == "session/update":
                    p = event.get("params", {})
                    if p.get("sessionId") != self.session:
                        continue
                    update = p.get("update", {})
                    if update.get("sessionUpdate") == "config_option_update":
                        self.config = update.get("configOptions", self.config)
                    elif update.get("sessionUpdate") == "agent_message_chunk":
                        print(clean(update.get("content", {}).get("text", "")), end="", flush=True)
                    elif update.get("sessionUpdate") == "tool_call":
                        print("\n[Tool] " + clean(update.get("title", ""))[:150])
                continue
            if event.get("id") != number:
                continue
            if "error" in event:
                if cancelling:
                    return {"stopReason": "cancelled"}
                raise ProtocolError(request_error(method, event["error"]))
            result = event.get("result", {})
            self.config = result.get("configOptions", self.config)
            return result

    def models(self):
        result = {}
        for cfg in self.config:
            if cfg.get("id") != "model":
                continue
            for group in cfg.get("options", []):
                for model in group.get("options", [group]):
                    try:
                        pair = json.loads(model["value"])
                        if len(pair) == 2 and all(isinstance(k, str) for k in pair):
                            result["/".join(pair)] = model["value"]
                    except (ValueError, KeyError, TypeError):
                        continue
        return result

    def wait_model(self, name):
        deadline = time.monotonic() + 5
        while name not in self.models():
            try:
                event = self.read(deadline)
            except ProtocolError:
                break
            if "id" in event and "method" in event:
                self.write(id=event["id"], error={"code": -32601, "message": "Unsupported request"})
            p = event.get("params", {})
            update = p.get("update", {})
            if (p.get("sessionId") == self.session and
                    update.get("sessionUpdate") == "config_option_update"):
                self.config = update.get("configOptions", self.config)
        if name not in self.models():
            raise ProtocolError("Unknown model. Use /models to see available providers.")
        return self.models()[name]

    def set_option(self, key, value):
        self.ready = False
        result = self.request("session/set_config_option", {
            "sessionId": self.session, "configId": key, "value": value,
        })
        if not any(row.get("id") == key and row.get("currentValue") == value
                   for row in result.get("configOptions", [])):
            raise ProtocolError("DSH did not confirm that configuration. Use /new to retry.")
        self.ready = True

    def close_session(self):
        self.ready = False
        if self.session:
            try:
                self.request("session/close", {"sessionId": self.session})
            except ProtocolError:
                pass
            self.session = None

    def start(self):
        self.close_session()
        result = self.request("session/new", {"cwd": os.getcwd(), "mcpServers": []})
        self.session = result["sessionId"]
        self.submitted = False
        if self.model:
            self.set_option("model", self.wait_model(self.model))
        if self.effort:
            self.set_option("reasoning_effort", self.effort)
        self.ready = True
        current = next((row.get("currentValue") for row in self.config if row.get("id") == "model"), None)
        active = next((name for name, value in self.models().items() if value == current), "profile default")
        print("DSH · " + clean(self.model or active) + " · " + clean(os.environ["DSH_PERMISSION_MODE"]))

    def loop(self):
        print("DeepSeek Harness   /new  /models  /exit")
        print("/model provider/model  /effort level  Ctrl+C to stop")
        self.start()
        while True:
            try:
                text = input("DSH › ").strip()
                if not text:
                    continue
                if text in ("/exit", "/quit"):
                    break
                if text == "/new":
                    self.start()
                elif text == "/models":
                    for model in self.models():
                        print(clean(model))
                elif text.startswith(("/model ", "/effort ")) and self.submitted:
                    raise ProtocolError("This conversation is locked. Use /new to change settings.")
                elif not self.ready:
                    raise ProtocolError("The selected route is unavailable. Use /new to retry.")
                elif text.startswith("/model "):
                    name = text[7:].strip()
                    if name not in self.models():
                        raise ProtocolError("Unknown model. Use /models.")
                    self.set_option("model", self.models()[name])
                    self.model, self.effort = name, ""
                    print(clean(name))
                elif text.startswith("/effort "):
                    level = text[8:].strip()
                    self.set_option("reasoning_effort", level)
                    self.effort = level
                    print(clean(level))
                else:
                    if self.model and not any(
                        cfg.get("id") == "model" and cfg.get("currentValue") == self.models().get(self.model)
                        and cfg.get("currentValue") for cfg in self.config
                    ):
                        self.ready = False
                        raise ProtocolError("DSH model changed. Use /new to retry.")
                    self.submitted = True
                    self.request("session/prompt", {
                        "sessionId": self.session, "prompt": [{"type": "text", "text": text}],
                    })
                    print()
            except ProtocolError as error:
                print("\n" + str(error))

    def stop(self):
        self.process.stdin.close()
        try:
            self.process.wait(timeout=2)
        except subprocess.TimeoutExpired:
            self.process.terminate()
            try:
                self.process.wait(timeout=2)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait()
        self.patch.cleanup()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("cli")
    parser.add_argument("--model", default="")
    parser.add_argument("--effort", default="")
    parser.add_argument("--permission", choices=("read-only", "workspace-write", "danger-full-access"), default="read-only")
    args = parser.parse_args()
    os.environ["DSH_PERMISSION_MODE"] = args.permission
    terminal = None
    try:
        terminal = Terminal(args)
        terminal.loop()
    except (KeyboardInterrupt, EOFError):
        print()
    except BrokenPipeError:
        print("DSH closed the connection. Check progress before resending.")
        return 1
    except (KeyError, ValueError, OSError, ProtocolError) as error:
        print(str(error) if isinstance(error, ProtocolError) else "Unable to open DSH.")
        return 1
    finally:
        if terminal:
            terminal.stop()
    return 0


if __name__ == "__main__":
    sys.exit(main())
