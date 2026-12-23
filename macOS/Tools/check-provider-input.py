"""Run installed CLIs against isolated local fixtures. No profile or live model is used."""
from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer
from pathlib import Path
import shutil,tempfile,subprocess,json,threading,os

class Messages(BaseHTTPRequestHandler):
    def log_message(self,*args): pass
    asked=False
    answered=False
    def do_POST(self):
        body=self.rfile.read(int(self.headers.get("Content-Length",0)))
        if self.path.split("?")[0] != "/v1/messages":
            self.send_error(404)
            return
        data=json.loads(body)
        tools=[t.get("name") for t in data.get("tools",[])]
        first=not Messages.asked and "AskUserQuestion" in tools
        if first: Messages.asked=True
        elif Messages.asked and b"PDF" in body and b"tool_result" in body: Messages.answered=True
        self.send_response(200)
        self.send_header("Content-Type","text/event-stream")
        self.end_headers()
        def send(name, **rest):
            event=dict(type=name,**rest)
            self.wfile.write(("event: "+name+"\ndata: "+json.dumps(event)+"\n\n").encode())
            self.wfile.flush()
        send("message_start",message=dict(id="msg_a" if first else "msg_b",type="message",role="assistant",model="claude-sonnet-4-6",content=[],stop_reason=None,stop_sequence=None,usage=dict(input_tokens=12,output_tokens=1)))
        if first:
            send("content_block_start",index=0,content_block=dict(type="tool_use",id="toolu_question",name="AskUserQuestion",input={}))
            form=dict(questions=[dict(header="Output",question="Output format?",multiSelect=False,options=[dict(label="PDF",description="File"),dict(label="Text",description="Plain text")])])
            send("content_block_delta",index=0,delta=dict(type="input_json_delta",partial_json=json.dumps(form)))
        else:
            send("content_block_start",index=0,content_block=dict(type="text",text=""))
            send("content_block_delta",index=0,delta=dict(type="text_delta",text="COMPLETE"))
        send("content_block_stop",index=0)
        send("message_delta",delta=dict(stop_reason="tool_use" if first else "end_turn",stop_sequence=None),usage=dict(output_tokens=14))
        send("message_stop")

def probe(name, command, folder, env, initial):
    with subprocess.Popen(command,cwd=folder,env=env,stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,text=True) as proc:
        def write(data):
            proc.stdin.write(json.dumps(data)+"\n")
            proc.stdin.flush()
        stop=threading.Timer(25,proc.kill)
        stop.start()
        handled=False
        try:
            write(initial)
            for line in proc.stdout:
                msg=json.loads(line)
                if name=="agy":
                    assert msg["id"]==1 and "agentCapabilities" in msg["result"]
                    print("PASS installed Antigravity ACP initialize, isolated profile")
                    break
                if msg.get("type")=="control_request":
                    req=msg["request"]
                    if req.get("tool_name")=="AskUserQuestion":
                        handled=True
                        payload=dict(behavior="allow",updatedInput={**req["input"],"answers":{"Output format?":"PDF"}},toolUseID=req["tool_use_id"])
                    else:
                        payload=dict(behavior="deny",message="Not a question")
                    write(dict(type="control_response",response=dict(subtype="success",request_id=msg["request_id"],response=payload)))
                if msg.get("type")=="result":
                    assert handled and Messages.answered and "COMPLETE" in msg["result"],(handled,Messages.asked,Messages.answered,msg.get("subtype"))
                    print("PASS installed Claude Code AskUserQuestion → local answer → tool_result → completion")
                    break
            else:raise RuntimeError((name,proc.poll()))
        finally:
            stop.cancel()
            proc.stdin.close()
            if proc.poll() is None:proc.terminate()

if __name__=="__main__":
    with tempfile.TemporaryDirectory() as tmp,ThreadingHTTPServer(("127.0.0.1",0),Messages) as listener:
        threading.Thread(target=listener.serve_forever,daemon=True).start()
        env=dict(HOME=tmp,TMPDIR=tmp,LANG="en_US.UTF-8",PATH="/usr/bin:/bin:/opt/homebrew/bin",CFFIXED_USER_HOME=tmp)
        probe("agy",[shutil.which("agy"),"acp","--stdio","--disable-telemetry","--app-data-dir",tmp],tmp,env,
              dict(jsonrpc="2.0",id=1,method="initialize",params=dict(protocolVersion=1,clientCapabilities=dict(elicitation=dict(form={})))))
        env.update(CLAUDE_CONFIG_DIR=tmp+"/config",ANTHROPIC_API_KEY="loopback-fixture",
                   ANTHROPIC_BASE_URL="http://127.0.0.1:"+str(listener.server_port),CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC="1")
        binary=shutil.which("claude") or str(Path.home()/".local/bin/claude")
        probe("claude",[binary,"--print","--no-session-persistence","--strict-mcp-config","--verbose","--input-format","stream-json","--output-format","stream-json","--permission-prompt-tool","stdio","--replay-user-messages","--permission-mode","plan","--tools","AskUserQuestion"],tmp,env,
              dict(type="user",message={"role":"user","content":"Ask for an output format."}))
        listener.shutdown()
