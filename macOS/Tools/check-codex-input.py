"""Exercise the installed app-server against a loopback-only synthetic model.
Uses a disposable home, never calls a real model or opens a desktop client."""
import json, os, subprocess, tempfile, threading, shutil, shlex, sys
from pathlib import Path
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

home_mode = "--home" in sys.argv
if home_mode:
    sys.argv.remove("--home")
    sys.argv.append("--goal")
goal_mode = "--goal" in sys.argv
if goal_mode:
    sys.argv.remove("--goal")
    assert len(sys.argv) == 2, "Supply the isolated check-work-chat.sh executable"

class Model(BaseHTTPRequestHandler):
    rounds = 0
    def log_message(self,*args): pass
    def do_POST(self):
        assert self.path == "/v1/responses"
        data=json.loads(self.rfile.read(int(self.headers["content-length"])))
        Model.rounds += 1
        self.send_response(200)
        self.send_header("Content-Type","text/event-stream")
        self.end_headers()
        def emit(event,**kw):
            name="response."+event
            self.wfile.write(("event: "+name+"\ndata: "+json.dumps(dict(type=name,**kw))+"\n\n").encode())
            self.wfile.flush()
        one=dict(id="resp_"+str(Model.rounds),object="response",output=[],status="in_progress")
        emit("created",response=one)
        if Model.rounds==1 or (home_mode and Model.rounds in (2,3)):
            # The desktop build advertises tools inside the input, the standalone binary in tools.
            first_goal=home_mode and Model.rounds==1
            if first_goal:
                assert "jarvis_schedule" in str(data)
            if home_mode and any(x.get("type")=="additional_tools" for x in data["input"]):
                # Desktop CLI exposes lazy namespaces. The round trip below must
                # still create a durable goal and produce a completion receipt.
                assert "goals" in str(data)
            else:
                assert ("create_goal" if first_goal else "update_goal" if goal_mode else "request_user_input") in str(data)
            if goal_mode:
                assert "LOOPBACK_CONTEXT" in str(data["input"])
            question=dict(id="format",header="Format",question="Output format?",options=[
                dict(label="PDF",description="Single file"),dict(label="Slides",description="Presentation")])
            part=dict(type="function_call",id="fc_local",call_id="call_local",name="request_user_input",
                      arguments=json.dumps(dict(questions=[question])),status="completed")
            if goal_mode:
                desktop=any(x.get("type")=="additional_tools" for x in data["input"])
                if desktop:
                    part=dict(type="custom_tool_call",name="exec",namespace="functions",input='text(await tools.goals__update_goal({status:"complete"}))',call_id="call_local",id="ctc_test",status="completed")
                else:part.update(name="update_goal",arguments=json.dumps(dict(status="complete")))
                if first_goal:
                    part.update(call_id="call_create",id="create_goal_test")
                    if desktop:part.update(input='text(await tools.goals__create_goal({objective:"LOOPBACK_CONTEXT"}))')
                    else:part.update(name="create_goal",arguments=json.dumps(dict(objective="LOOPBACK_CONTEXT")))
                elif home_mode and Model.rounds==2:
                    part=dict(type="function_call",name="jarvis_schedule",arguments=json.dumps(dict(prompt="LOCAL_TIMER",minutes=2,frequency="once")),call_id="call_schedule",id="fc_schedule",status="completed")
                elif home_mode:
                    assert "Saved in Jarvis" in str(data["input"])
            emit("output_item.added",output_index=0,item={**part,("arguments" if "arguments" in part else "input"):"","status":"in_progress"})
        else:
            assert Model.rounds == (4 if home_mode else 2)
            if not goal_mode:
                assert "PDF" in str([x for x in data["input"] if x.get("type")=="function_call_output"])
            part=dict(type="message",role="assistant",id="msg_local",status="completed",
                      content=[dict(type="output_text",text="INPUT_OK",annotations=[])])
            emit("output_item.added",output_index=0,item={**part,"content":[],"status":"in_progress"})
            emit("output_text.delta",item_id=part["id"],output_index=0,content_index=0,delta="INPUT_OK")
        emit("output_item.done",output_index=0,item=part)
        emit("completed",response={**one,"status":"completed","output":[part]})

def check(binary):
    Model.rounds = 0
    with tempfile.TemporaryDirectory() as tmp,ThreadingHTTPServer(("127.0.0.1",0),Model) as server:
        threading.Thread(target=server.serve_forever,daemon=True).start()
        folder=Path(tmp)
        cfg=folder/".codex"
        cfg.mkdir()
        (cfg/"config.toml").write_text(f'''model_provider = "local_test"
model = "gpt-6.3-astra"
cli_auth_credentials_store = "file"
check_for_update_on_startup = false
approval_policy = "never"
sandbox_mode = "read-only"
[model_providers.local_test]
name = "Local test"
base_url = "http://127.0.0.1:{server.server_port}/v1"
wire_api = "responses"
requires_openai_auth = false
supports_websockets = false
''')
        env=dict(HOME=tmp,CODEX_HOME=str(cfg),TMPDIR=tmp,PATH="/usr/bin:/bin",LANG="en_US.UTF-8")
        if len(sys.argv)==2:
            # Only the isolated Tools/check-assistant.sh binary resolves mock-assistant.
            entry=folder/"QuestionCheck"
            shutil.copy2(sys.argv[1],entry)
            stub=folder/"mock-assistant"
            stub.write_text("#!/bin/sh\nexec /usr/bin/env -i " + " ".join(shlex.quote(key+"="+value) for key,value in env.items())+
                            " "+shlex.quote(binary)+' "$@"\n')
            stub.chmod(0o700)
            subprocess.run([entry,"--loopback-home" if home_mode else "--loopback-goal" if goal_mode else "--loopback-questions"],cwd=tmp,env={**env,"CFFIXED_USER_HOME":tmp},timeout=40,check=True)
            assert Model.rounds==(4 if home_mode else 2)
            server.shutdown()
            return
        proc=subprocess.Popen([binary,"app-server","--listen","stdio://"],stdin=subprocess.PIPE,stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL,text=True,env=env,cwd=tmp)
        timer=threading.Timer(24,proc.kill)
        timer.start()
        def send(**obj):
            proc.stdin.write(json.dumps(obj)+"\n")
            proc.stdin.flush()
        try:
            send(id=1,method="initialize",params=dict(clientInfo=dict(name="jarvis_mac",version="1"),capabilities=dict(experimentalApi=True)))
            answered=resolved=success=streamed=False
            for line in proc.stdout:
                obj=json.loads(line)
                p=obj.get("params",{})
                method=obj.get("method")
                if obj.get("error"):
                    raise ValueError(obj["error"].get("code"))
                if obj.get("id")==1 and not method:
                    send(method="initialized",params={})
                    send(id=3,method="thread/start",params=dict(ephemeral=True,model="gpt-6.3-astra",cwd=tmp,
                         sandbox="read-only",approvalPolicy="never",config=dict(features=dict(default_mode_request_user_input=True))))
                elif obj.get("id")==3 and not method:
                    tid=obj["result"]["thread"]["id"]
                    send(id=4,method="turn/start",params=dict(threadId=tid,input=[dict(type="text",text="Ask for a format.")]))
                elif method=="item/tool/requestUserInput":
                    assert p["threadId"]==tid and p["turnId"] and p["questions"][0]["id"]=="format"
                    print("request",type(obj["id"]).__name__, "blocking",p.get("isBlocking"),"free text",p["questions"][0].get("isOther"))
                    send(id=obj["id"],result=dict(answers=dict(format=dict(answers=["PDF"]))))
                    answered=True
                elif method=="serverRequest/resolved": resolved=True
                elif method=="item/agentMessage/delta": streamed=True
                elif method=="turn/completed":
                    success=p["turn"]["status"]=="completed"
                    break
            assert (answered and resolved and streamed and success and Model.rounds==2),(answered,resolved,streamed,success,Model.rounds)
            print("PASS installed Codex app-server request, response, resolution, delta and completion", binary)
        finally:
            timer.cancel()
            proc.stdin.close()
            if proc.poll() is None:proc.terminate()
            proc.wait(timeout=4)
            server.shutdown()

if __name__=="__main__":
    for path in dict.fromkeys(["/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",shutil.which("codex")]):
        if path and Path(path).is_file():check(path)
