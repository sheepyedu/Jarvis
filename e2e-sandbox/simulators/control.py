"""Run: python3 -B simulators/control.py --world-dir /path/to/world [--app-control-file ...]."""

import argparse
import atexit
import fcntl
import hmac
import http.client
import json
import math
import os
import secrets
import signal
import sys
import threading
import time
from collections import deque
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

sys.dont_write_bytecode = True
if __package__ in ("", None):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from simulators import (
    LOOPBACK,
    agents,
    bounded_read,
    connectors,
    local_path,
    local_request,
    now,
    privacy_filter,
    private_write,
    remote_cluster,
    strict_json,
    voice_bus,
)


class Sandbox:
    def __init__(self, world_dir, app_control_file=None, port=0):
        self.world = Path(world_dir).resolve()
        self.tmp = local_path(self.world, "tmp")
        self.tmp.mkdir(mode=0o700, parents=True, exist_ok=True)
        self.manifest_path = local_path(self.world, "tmp/sandboxd.json")
        self.app_file = Path(
            app_control_file or os.getenv("JARVIS_SANDBOX_CONTROL_FILE") or self.tmp / "app-control.json"
        )
        if not self.app_file.is_absolute():
            self.app_file = self.app_file.absolute()
        # Normalize macOS /var aliases but never follow links inside the world.
        if not self.app_file.is_relative_to(self.tmp):
            self.app_file = self.app_file.parent.resolve() / self.app_file.name
        self.app_file = local_path(self.tmp, self.app_file)
        self.port = port
        self.token = secrets.token_urlsafe(32)
        self.agent_token = secrets.token_urlsafe(32)
        self.agent_file = None
        self.closed = self.started = False
        self.close_lock = threading.Lock()
        self.stop = threading.Event()
        self.lock = threading.RLock()
        self.events = deque(maxlen=4096)
        self.seq = 0
        self.launch_mode = os.getenv("JARVIS_SANDBOX_AGENT_MODE")
        self.cfg = agents.configure(agents.DEFAULT, {"mode": self.launch_mode or "sim"})
        self.filter = privacy_filter.PrivacyFilter(
            self.world, emit=self.emit, verify_port=self.filter_ready
        )
        self.voice = voice_bus.VoiceBus(self.world)
        self.hub = connectors.ConnectorHub(self.emit)
        self.remote = self.http = self.thread = self.world_fd = None
        self.offset = 0
        self.clock({"offsetSec": float(os.getenv("JARVIS_SANDBOX_CLOCK_OFFSET_SEC", "0"))})

    def emit(self, kind, **fields):
        with self.lock:
            self.seq += 1
            self.events.append(dict(fields, kind=kind, id=self.seq, at=now()))

    def start(self):
        with self.lock:
            if self.started or self.closed:
                raise RuntimeError("sandbox instance has already been started or closed")
            self.started = True
        atexit.register(self.close)
        try:
            self.world_fd = os.open(self.tmp, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
            fcntl.flock(self.world_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            self.manifest_path.unlink(missing_ok=True)
            shims = agents.install_shims(self.world)
            self.http = ThreadingHTTPServer((LOOPBACK, self.port), Handler)
            self.http.fabric = self
            self.port = self.http.server_port
            self.url = f"http://{LOOPBACK}:{self.port}"
            self.agent_file = local_path(self.world, "tmp/shims/agent-control.json")
            private_write(self.agent_file, json.dumps({"url": self.url, "token": self.agent_token}))
            self.hub.start()
            self.remote = remote_cluster.RemoteCluster(self.world, shims, self.emit).start()
            self.filter.start()
            self.manifest = {
                "world": self.world.name,
                "port": self.port,
                "pid": os.getpid(),
                "url": self.url,
                "token": self.token,
                "subsystems": {
                    "connectors_url": self.hub.url,
                    "remote_nodes": self.remote.manifest(),
                    "filter_client": self.filter.status(),
                    "agent_shim_dir": str(shims),
                },
            }
            self.thread = threading.Thread(
                target=self.http.serve_forever, args=(0.05,), name="sandboxd", daemon=True
            )
            self.thread.start()
            self.emit("sandbox.started", world=self.world.name)
            private_write(self.manifest_path, json.dumps(self.manifest, ensure_ascii=False))
            return self
        except BaseException:
            self.close()
            raise

    def close(self):
        # An embedded server has no CLI wait loop. Serialize HTTP, signal and
        # atexit shutdown so none can return before the daemons are reaped.
        with self.close_lock:
            self._close()

    def _close(self):
        if self.closed:
            return
        self.closed = True
        self.stop.set()
        atexit.unregister(self.close)
        if self.thread and self.thread.is_alive():
            self.http.shutdown()
            self.thread.join()
        if self.http:
            self.http.server_close()
        self.filter.close()
        self.hub.close()
        if self.remote:
            self.remote.close()
        if self.agent_file:
            self.agent_file.unlink(missing_ok=True)
        if self.world_fd is not None:
            try:
                if (
                    self.manifest_path.is_file()
                    and strict_json(bounded_read(self.manifest_path, 65536, credential=True)).get("token")
                    == self.token
                ):
                    self.manifest_path.unlink()
            except (ValueError, OSError, AttributeError, RecursionError):
                pass
            os.close(self.world_fd)
            self.world_fd = None

    def app(self, path, data=None, timeout=4):
        try:
            pin = strict_json(bounded_read(local_path(self.world, self.app_file), 65536, credential=True))
            if (
                type(pin["port"]) is not int
                or not 0 < pin["port"] < 65536
                or pin["port"] == self.port
                or not isinstance(pin["token"], str)
                or not pin["token"]
                or not pin["token"].isascii()
                or not pin["token"].isprintable()
                or type(pin["pid"]) is not int
                or pin["pid"] < 1
            ):
                raise ValueError("incorrect App control manifest")
            status, _, raw = local_request(pin["port"], pin["token"], "/v1/sandbox/health", timeout=timeout)
            health = strict_json(raw)
            if (
                status != 200
                or not isinstance(health, dict)
                or health.get("ok") is not True
                or type(health.get("pid")) is not int
                or health["pid"] != pin["pid"]
                or health.get("bundleId") != "local.jarvis.sandbox"
                or health.get("world") != self.world.name
            ):
                raise ValueError("App control belongs to another world")
            code, _, raw = local_request(pin["port"], pin["token"], path, data, timeout=timeout)
            return code, strict_json(raw)
        except (
            ValueError,
            OSError,
            http.client.HTTPException,
            KeyError,
            TypeError,
            OverflowError,
            RecursionError,
        ):
            return 503, {"error": "App control unavailable"}

    def filter_ready(self, port):
        status, state = self.app("/v1/sandbox/state", timeout=0.8)
        return status == 200 and isinstance(state, dict) and state.get("filterPort") == port

    def clock(self, data=None):
        with self.lock:
            if data is not None:
                if len(data) != 1:
                    raise ValueError("expected one clock change")
                if data.get("reset") is True:
                    offset = 0
                elif isinstance(data.get("iso"), str):
                    stamp = datetime.fromisoformat(data["iso"].replace("Z", "+00:00"))  # noqa: FURB162 - system Python 3.9
                    if stamp.tzinfo is None:
                        raise ValueError("timezone required")
                    offset = stamp.timestamp() - time.time()
                elif type(data.get("offsetSec")) in (int, float):
                    offset = data["offsetSec"]
                elif type(data.get("advanceSec")) in (int, float):
                    offset = self.offset + data["advanceSec"]
                else:
                    raise ValueError("invalid clock change")
                if not math.isfinite(offset) or abs(offset) > 3155760000:
                    raise ValueError("clock out of range")
                self.offset = offset
            return {
                "clockIso": datetime.fromtimestamp(time.time() + self.offset, timezone.utc).isoformat(),  # noqa: UP017 - system Python 3.9
                "clockOffsetSec": self.offset,
            }

    def status(self):
        code, app = self.app("/v1/sandbox/state", timeout=0.6)
        linked = code == 200 and isinstance(app, dict)
        if linked and "clockOffsetSec" in app:
            try:
                self.clock({"offsetSec": app["clockOffsetSec"]})
            except (ValueError, OverflowError):
                linked = False
        nodes = self.remote.status()
        with self.lock:
            recent = list(self.events)[-60:]
            cfg = self.cfg
        return {
            "ok": True,
            "world": self.world.name,
            "pid": os.getpid(),
            "agents": cfg,
            "agentModeLocked": self.launch_mode == "sim",
            "connectors": self.hub.status(),
            "remote_cluster": nodes,
            "chaos": {n["name"]: n["action"] for n in nodes},
            "privacy_filter": self.filter.status(),
            "voice_bus": self.voice.status(),
            "clock": self.clock(),
            "appConnected": linked,
            "events": recent,
        }

    def route(self, path, body):
        if self.closed:
            return 503, {"error": "Simulator is stopping"}
        if path.startswith("/v1/sandbox/"):
            code, result = self.app(path, body)
            if body is not None:
                self.emit("app.action", path=path, status=code)
            return code, result
        if body is None:
            if path == "/v1/status":
                return 200, self.status()
            if path == "/v1/events":
                with self.lock:
                    return 200, {"events": list(self.events)}
            return 404, {"error": "unknown GET route"}
        if path == "/v1/agents/event":
            kind = body.pop("kind")
            if kind not in (
                "agent.rpc",
                "agent.launch",
                "agent.exec",
                "agent.steer",
                "agent.tool",
                "agent.tool_result",
            ):
                raise ValueError("invalid agent event")
            self.emit(kind, **body)
            return 200, self.cfg
        if path == "/v1/agents/mode":
            if self.launch_mode == "sim" and body.get("mode") == "real":
                raise ValueError("real agents must be explicitly enabled at launch")
            with self.lock:
                self.cfg = agents.configure(self.cfg, body)
                self.emit(
                    "agents.mode",
                    mode=self.cfg["mode"],
                    fault=self.cfg["fault"],
                    steerAccept=self.cfg["steerAccept"],
                )
                result = self.cfg
        elif path == "/v1/inject/message":
            source = body["source"]
            # A provider becomes visible at the same time as its sensitivity
            # metadata. Leases cannot observe a new ID before it is classified.
            with self.filter.lock:
                if source in connectors.LOCAL:
                    result = connectors.inject_local_source(
                        self.world, source, body, mark_sensitive=self.filter.mark_sensitive
                    )
                else:
                    result = self.hub.inject_message(source, body)
                    if body.get("sensitive") is True:
                        self.filter.mark_sensitive(source, result["id"])
            self.emit(
                "message.injected",
                source=source,
                recordId=result["id"],
                sensitive=body.get("sensitive", False),
            )
        elif path == "/v1/remote/chaos":
            result = {"nodes": self.remote.chaos(**body)}
        elif path == "/v1/filter/mode":
            result = self.filter.configure(**body)
            self.emit("filter.mode", mode=result["mode"])
        elif path == "/v1/voice/clip":
            result = self.voice.clip(**body)
            self.emit("voice.clip", scenario=result["scenario"], durationSec=result["durationSec"])
        elif path == "/v1/clock":
            if self.app_file.is_file():
                return self.route("/v1/sandbox/clock", body)
            result = self.clock(body)
            self.emit("clock.changed", **result)
        elif path == "/v1/shutdown":
            self.emit("sandbox.shutdown")
            result = {}
        else:
            return 404, {"error": "unknown POST route"}
        return 200, {"ok": True, **result}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def setup(self):
        self.request.settimeout(4)
        super().setup()

    def respond(self, status, data):
        html = isinstance(data, str)
        raw = data.encode() if html else json.dumps(data, ensure_ascii=False, allow_nan=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", "text/html; charset=utf-8" if html else "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header(
            "Content-Security-Policy",
            "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; connect-src 'self'; frame-ancestors 'none'",
        )
        self.end_headers()
        self.wfile.write(raw)

    def handle_request(self):
        fabric = self.server.fabric
        path = self.path.partition("?")[0]
        if len(self.headers.get_all("Host", [])) != 1 or len(self.headers.get_all("Origin", [])) > 1:
            return self.respond(403, {"error": "loopback only"})
        if self.headers.get("Host") not in (
            f"{LOOPBACK}:{fabric.port}",
            f"localhost:{fabric.port}",
        ) or self.headers.get("Origin", fabric.url) not in (fabric.url, f"http://localhost:{fabric.port}"):
            return self.respond(403, {"error": "loopback only"})
        if self.command == "GET" and path == "/":
            return self.respond(200, DASHBOARD)
        auth = self.headers.get_all("Authorization", [])
        agent_endpoint = (
            self.command == "POST"
            and path == "/v1/agents/event"
            and len(auth) == 1
            and hmac.compare_digest(auth[0].encode(), ("Bearer " + fabric.agent_token).encode())
        )
        if len(auth) != 1 or not (
            agent_endpoint or hmac.compare_digest(auth[0].encode(), ("Bearer " + fabric.token).encode())
        ):
            return self.respond(401, {"error": "bearer token required"})
        try:
            body = None
            if self.command == "POST":
                size = int(self.headers.get("Content-Length", "0"))
                if (
                    not 0 <= size <= 1048576
                    or self.headers.get_all("Transfer-Encoding")
                    or len(self.headers.get_all("Content-Length", [])) > 1
                ):
                    return self.respond(413, {"error": "invalid length"})
                raw = self.rfile.read(size)
                if len(raw) != size:
                    raise ValueError("truncated request")
                body = strict_json(raw or b"{}")
                if not isinstance(body, dict):
                    raise ValueError("expected object")
            code, data = fabric.route(path, body)
            if agent_endpoint and code == 200:
                data = dict(data, mode="sim")
        except (ValueError, TypeError, KeyError, AttributeError, OverflowError, RecursionError):
            code, data = 400, {"error": "invalid request"}
        except OSError:
            code, data = 503, {"error": "local service unavailable"}
        try:
            self.respond(code, data)
        except (BrokenPipeError, ConnectionResetError):
            pass
        finally:
            if self.command == "POST" and path == "/v1/shutdown" and code == 200:
                fabric.close()

    do_GET = do_POST = handle_request


DASHBOARD = r"""<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Jarvis · Sandbox control</title>
<style>
:root{color-scheme:dark;--mint:#72ebc4;--ink:#f2f5fb;--hint:#97a9bc;--rule:#283748}
*{box-sizing:border-box}body{background:#0a1019;color:var(--ink);font:14px/1.55 system-ui;margin:0 auto;padding:36px 4vw;max-width:1450px}
header,section,footer,.row{display:flex;align-items:center;gap:10px;flex-wrap:wrap}header,footer{justify-content:space-between}
header{margin-bottom:22px}.logo{background:var(--mint);border-radius:10px;color:#091e20;padding:5px 11px;font-weight:900;font-size:19px}
h1,h2,p{margin:0}h1{font-size:22px;letter-spacing:-.6px}h2{font-weight:550;font-size:16px}
main{display:grid;gap:15px;grid-template-columns:repeat(3,minmax(0,1fr))}
section{align-items:stretch;flex-direction:column;background:#111c29;border:1px solid var(--rule);border-radius:16px;padding:20px}
section p,.muted,footer{color:var(--hint)}.wide{grid-column:span 2}.full{grid-column:1/-1}
input,button,select{font:inherit;color:var(--ink);border:1px solid #36495e;background:#162435;border-radius:8px;padding:7px 10px;max-width:100%}
button{cursor:pointer}button:hover,button:focus-visible{background:#23495a;border-color:var(--mint)}button.primary{background:var(--mint);color:#0c2921;border-color:var(--mint);font-weight:600}
strong,output{color:var(--mint)}output{font:16px ui-monospace,monospace}#auth{display:flex;gap:7px}
#auth input{width:220px}.row input[type=number]{width:90px}.row input[type=text]{flex:1;min-width:120px}
#log{height:218px;overflow:auto;font:13px/1.8 ui-monospace,monospace;overflow-wrap:anywhere}
#log div{border-bottom:1px solid var(--rule);padding:4px 0}#log time{color:var(--hint);margin-right:14px}
#log b{color:var(--mint);margin-right:14px}#result{overflow-wrap:anywhere;color:#c6cfee}
.node{padding:10px 0;border-top:1px solid var(--rule)}.node b{min-width:56px}.node output{margin-right:auto;font-size:13px}
footer{padding-top:16px}#message{color:#f7cc85;min-height:22px;margin-bottom:7px}
@media(max-width:1050px){main{grid-template-columns:1fr 1fr}}
@media(max-width:700px){body{padding:22px 15px}main{grid-template-columns:1fr}.wide{grid-column:1}.row{gap:6px}section{padding:15px}}
</style></head>
<body><header><div class="row"><span class="logo">J</span><h1>Sandbox control</h1><span class="muted" id="world">Local simulator</span></div>
<form id="auth"><input id="key" type="password" placeholder="sandboxd.json token" aria-label="Bearer token" required>
<button class="primary">Connect</button></form><strong id="connection">Waiting</strong></header>
<div id="message" role="status"></div>
<main>
<section class="wide"><h2>Remote cluster</h2><p>Change live connections to the two local JarvisRemote nodes.</p>
<div id="nodes"></div><div class="row"><label>Delay <input id="latency" type="number" min="0" value="500"> ms</label>
<label>Drop <input id="duration" type="number" min=".1" step=".1" value="3"> s</label></div></section>
<section><h2>Privacy filter</h2><output id="filterStatus">—</output><p id="counters">No decisions yet</p>
<div class="row"><select id="policy" aria-label="Filter mode"><option>drop_sensitive</option><option>allow_all</option>
<option>drop_all</option><option>offline</option><option>timeout_504</option></select><button id="applyFilter">Apply</button></div></section>
<section><h2>Agents</h2><output id="agentState">—</output><div class="row">
<select id="mode" aria-label="Agent mode"><option>sim</option><option>real</option></select>
<select id="fault" aria-label="Fault"><option value="">No fault</option><option>slow</option><option>quota</option><option>404</option><option>crash</option></select></div>
<div class="row"><label><input id="steer" type="checkbox" checked> Accept steer</label><button id="applyAgent">Apply</button></div></section>
<section><h2>Connectors</h2><p id="counts">Awaiting hub</p><div class="row"><select id="source" aria-label="Source">
<option>feishu</option><option>wecom</option><option>notion</option><option>gmail</option><option>github</option>
<option>wechat</option><option>recording</option><option>codex</option><option>remote-codex</option></select><label><input id="sensitive" type="checkbox"> Sensitive</label><button id="inject">Inject</button></div>
<div class="row"><input type="text" id="text" placeholder="Synthetic message" aria-label="Synthetic message"></div></section>
<section><h2>Voice bus</h2><p>Mono PCM16 &nbsp;·&nbsp; 16 and 24 kHz</p><div class="row"><select id="scenario" aria-label="Scenario">
<option>normal</option><option>mid_pause</option><option>noise_knock</option><option>echo</option><option>stop_cmd</option><option>steer_followup</option>
</select><button id="clip">Generate</button></div><p id="result"></p></section>
<section class="full"><div class="row"><h2>Clock</h2><output id="clock">—</output><button id="hour">+1 hour</button>
<button id="day">+1 day</button><button id="reset">Reset</button><span class="muted" id="target"></span><button id="hud">Show HUD</button></div></section>
<section class="full"><div class="row"><h2>Event log</h2><span class="muted">Latest events first</span></div><div id="log"></div></section>
</main><footer><span>Jarvis / sandboxd</span><span>Loopback only · Refreshes every 2 s</span></footer>
<script>
const $=id=>document.getElementById(id), set=(id,v)=>$(id).textContent=v;
let token=new URLSearchParams(location.hash.slice(1)).get('token')||'',busy=false;
if(location.hash)history.replaceState(null,'',location.pathname);
async function api(path,body){
 const r=await fetch('/v1/'+path,{method:body?'POST':'GET',headers:{Authorization:'Bearer '+token,'Content-Type':'application/json'},body:body?JSON.stringify(body):undefined});
 const data=await r.json(); if(!r.ok)throw Error(data.error||r.status); return data;
}
function fail(e){set('message',e.message)}
function nodeRow(n){
 let row=document.createElement('div');row.className='row node';
 let label=document.createElement('b');label.textContent=n.name;row.append(label);
 let state=document.createElement('output');state.id='node-'+n.name;row.append(state);
 for(const action of ['online','offline','latency','drop']){
 let b=document.createElement('button');b.textContent=action[0].toUpperCase()+action.slice(1);
 b.onclick=()=>post('remote/chaos',{node:n.name,action,latencyMs:Number($('latency').value),durationSec:action==='drop'?Number($('duration').value):0});row.append(b)}
 $('nodes').append(row)
}
function draw(s){
 $('auth').style.display='none';set('connection','● Live');set('world',s.world);
 for(const n of s.remote_cluster){if(!$('node-'+n.name))nodeRow(n);
 set('node-'+n.name,n.action+(n.latencyMs?' / '+n.latencyMs+' ms':'')+' · '+n.connections+' open')}
 const f=s.privacy_filter,a=s.agents;
 $('mode').disabled=!!s.agentModeLocked;
 if(s.agentModeLocked)$('mode').value='sim';
 set('filterStatus',f.mode+' · '+(f.connected?'linked':'idle'));
 set('counters',f.batches_processed+' batches · '+f.records_in+' in · '+f.records_kept+' kept · '+f.records_dropped+' dropped');
 set('agentState',a.mode+' · '+(a.fault||'healthy')+' · steer '+(a.steerAccept?'on':'off'));
 set('counts',Object.entries(s.connectors.counts).map(([k,v])=>k+' '+v).join('  ·  '));
 set('clock',new Date(s.clock.clockIso).toLocaleString());set('target',s.appConnected?'App connected':'Simulator clock');$('hud').disabled=!s.appConnected;
 if(s.voice_bus.last)set('result',s.voice_bus.last.path);
 $('log').replaceChildren(...s.events.reverse().map(({at,kind,id,...fields})=>{
 const row=document.createElement('div'),stamp=document.createElement('time'),title=document.createElement('b');
 stamp.textContent=new Date(at).toLocaleTimeString();title.textContent=kind;
 row.append(stamp,title,document.createTextNode(JSON.stringify(fields).slice(0,420)));return row}))
}
async function refresh(){if(busy||!token)return;busy=true;try{draw(await api('status'))}
 catch(e){$('auth').style.display='flex';set('connection','Disconnected');fail(e)}finally{busy=false}}
async function post(route,body){try{await api(route,body);set('message','');await refresh()}catch(e){fail(e)}}
$('auth').onsubmit=e=>{e.preventDefault();token=$('key').value.trim();$('key').value='';set('message','');refresh()};
$('applyFilter').onclick=()=>post('filter/mode',{mode:$('policy').value});
$('applyAgent').onclick=()=>post('agents/mode',{mode:$('mode').value,fault:$('fault').value||null,steerAccept:$('steer').checked});
$('inject').onclick=()=>post('inject/message',{source:$('source').value,sender:'Sandbox',title:'Test record',text:$('text').value,sensitive:$('sensitive').checked});
$('clip').onclick=()=>post('voice/clip',{scenario:$('scenario').value});
$('hour').onclick=()=>post('clock',{advanceSec:3600});$('day').onclick=()=>post('clock',{advanceSec:86400});
$('reset').onclick=()=>post('clock',{reset:true});$('hud').onclick=()=>post('sandbox/navigate',{hudVisible:true});
refresh();setInterval(refresh,2000);
</script></body></html>"""


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--world-dir", "--world", required=True, type=Path)
    parser.add_argument("--app-control-file", type=Path)
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()
    server = Sandbox(args.world_dir, args.app_control_file, args.port)
    for sig in (signal.SIGTERM, signal.SIGINT):
        signal.signal(sig, lambda *_: server.stop.set())
    try:
        server.start()
        print(f"sandboxd listening at {server.url}", flush=True)
        server.stop.wait()
    finally:
        server.close()


if __name__ == "__main__":
    main()
