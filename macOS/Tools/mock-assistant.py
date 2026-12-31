#!/usr/bin/python3
"""Strict test double for the executable boundary, never contacts any service."""
import json
import subprocess
import sys
import time

def assignment(body):
    # A dispatched background agent must be told to execute the job in its own session.
    if "\nAssignment:\n" in body:
        assert "[NEEDS_INPUT]" in body
        return body.rsplit("\nAssignment:\n", 1)[1].strip()
    return body

args = sys.argv[1:]
# Interactive Work protocols, apart from the unchanged Home/Dreaming exec fixtures.
if args[0]=="models":
    print("gemini-4-neon-medium\tGemini Neon (Medium)")
    print("gemini-4-neon-high\tGemini Neon (High)")
    print("gemini-pro-orchestrator-neon\tOrchestrator (Neon)")
    sys.exit(0)
if args[0] in ("app-server", "acp"):
    home=False
    home_team=False
    local_home=False
    acp_model=acp_effort=None
    codex = args[0] == "app-server"
    session = "fixture-root"
    def line(**packet):
        print(json.dumps(packet), flush=True)
    def respond(req, result):
        line(id=req["id"],result=result)
    def notify(method,**params):
        line(method=method,params=params)
    for wire in sys.stdin:
        req=json.loads(wire)
        method=req.get("method")
        p=req.get("params",{})
        if method=="initialized":
            continue
        if method=="initialize":
            respond(req,dict(agentCapabilities={"promptCapabilities":{"image":True}}))
        elif method=="model/list":
            respond(req,{"data":[dict(model="gpt-6.3-astra",displayName="GPT-6.3-Astra",supportedReasoningEfforts=[{"reasoningEffort":"high"},{"reasoningEffort":"medium"}],serviceTiers=[{"id":"priority","name":"Fast"}],inputModalities=["text","image"])]})
        elif method=="config/read" and p.get("cwd","").rstrip("/").endswith("/HomeRunFixture"):
            local_home=True
            respond(req,{"config":{}})
        elif method=="thread/start" and local_home:
            has_goal = p["config"]["features"].get("goals", False)
            assert p["ephemeral"] == (not has_goal)
            has_timer=any(t["name"]=="jarvis_schedule" for t in p["dynamicTools"])
            respond(req,dict(thread=dict(id=session,ephemeral=p["ephemeral"]),modelProvider=p["modelProvider"]))
        elif method=="turn/start" and local_home:
            assert has_timer
            respond(req,dict(turn=dict(id="ht")))
            notify("turn/started",threadId=session,turn=dict(id="ht"))
            body = p["input"][0]["text"]
            if 'Current question (JSON): "QA_CODE_FILE"' in body:
                from pathlib import Path
                assert not has_goal
                assert "let abc = 1" not in body
                marker = "Local file path (JSON): "
                path = Path(json.loads(body.split(marker, 1)[1].splitlines()[0]))
                assert path.name == "quoted-code.md" and path.parent.name.startswith("Jarvis-Home-")
                assert path.stat().st_mode & 0o777 == 0o400
                assert path.parent.stat().st_mode & 0o777 == 0o700
                text = path.read_text()
                assert text.count("let abc = 1\n") == 15 * 2350
                assert text.count("FILENAME_BOUNDARY") == 15
                assert Path.cwd().name == "HomeRunFixture"
                Path("observed-quote-path").write_text(str(path))
                notify("item/completed",threadId=session,turnId="ht",item=dict(id="reply",type="agentMessage",text="FILE_OK"))
                notify("turn/completed",threadId=session,turn=dict(id="ht",status="completed"))
                continue
            assert has_goal
            goal=dict(objective="test",status="active",threadId=session,tokensUsed=1,timeUsedSeconds=1)
            notify("thread/goal/updated",threadId=session,goal=goal)
            line(id="home-schedule",method="item/tool/call",params=dict(threadId=session,turnId="ht",callId="ct",tool="jarvis_schedule",arguments=dict(minutes=1,prompt="定时测试",frequency="once")))
        elif req.get("id")=="home-schedule":
            assert req["result"]["success"] and "Saved in MemoraX Work" in str(req)
            goal.update(status="complete")
            notify("thread/goal/updated",threadId=session,goal=goal)
            notify("item/completed",threadId=session,turnId="ht",item=dict(type="agentMessage",id="reply",text="完成"))
            notify("turn/completed",threadId=session,turn=dict(id="ht",status="completed"))
        elif method=="config/read" and p.get("cwd","").rstrip("/").endswith("/HomeTeamFixture"):
            home_team=True
            respond(req,{"config":{"mcp_servers":{"ambient":{}}}})
        elif method=="config/read":
            respond(req,{"config":{}})
        elif method=="thread/start" and p.get("threadSource")=="jarvis_work":
            assert not p["ephemeral"] and p["config"]["features"]["goals"]
            respond(req,dict(thread=dict(id=session,ephemeral=False)))
        elif method=="thread/resume" and p.get("threadId")==session:
            assert "ephemeral" not in p and "dynamicTools" not in p
            respond(req,dict(thread=dict(id=session,ephemeral=False)))
        elif method=="thread/inject_items":
            assert p["threadId"]==session and p["items"][0]["role"]=="user"
            respond(req,{})
        elif method=="thread/goal/clear":
            assert p=={"threadId":session,"origin":"user"}
            respond(req,dict(cleared=True))
        elif method=="thread/goal/set":
            assert p["origin"]=="user" and p["threadId"]==session
            objective=p.get("objective","GOAL_PAUSE")
            goal=dict(objective=objective,status=p["status"],threadId=session,tokensUsed=12,timeUsedSeconds=3)
            respond(req,dict(goal=goal))
            if p["status"]=="paused":
                notify("turn/completed",threadId=session,turn=dict(id="turn1",status="completed"))
                continue
            notify("turn/started",threadId=session,turn=dict(id="turn1"))
            if p.get("objective")=="GOAL_PAUSE":
                continue
            notify("item/completed",threadId=session,turnId="turn1",item=dict(type="agentMessage",id="report",text="第一次核对"))
            notify("turn/completed",threadId=session,turn=dict(id="turn1",status="completed"))
            notify("turn/started",threadId=session,turn=dict(id="turn2"))
            goal.update(status="complete",tokensUsed=42)
            notify("thread/goal/updated",threadId=session,goal=goal)
            notify("item/completed",threadId=session,turnId="turn2",item=dict(type="agentMessage",id="final",text="目标已完成"))
            notify("turn/completed",threadId=session,turn=dict(id="turn2",status="completed"))
        elif method=="thread/start" and p.get("isolatedDynamicTools") and "modelProvider" in p:
            if any(item["name"]=="agent_status" for item in p["dynamicTools"]):
                assert all(item["name"] in ("agent_spawn","agent_status") for item in p["dynamicTools"])
                line(id=req["id"],error=dict(code=-32601,message="legacy callback host"))
                continue
            home=True
            assert p["sandbox"]=="read-only" and p["environments"]==[] and p["selectedCapabilityRoots"]==[]
            assert p["approvalPolicy"]=="never" and p["ephemeral"]
            names={v["name"] for v in p["dynamicTools"]}
            reads={"memory_catalog","memory_search","memory_get","memory_related"}
            assert names in (set(),reads,reads|{"desktop_search","database_search"})
            respond(req,dict(thread=dict(id=session),modelProvider="openai",sandbox=dict(type="readOnly"),isolatedDynamicTools=True))
        elif method=="thread/start" and home_team:
            assert p["config"]["mcp_servers"]["ambient"] == {"enabled":False}
            names={s["name"] for s in p["dynamicTools"]}
            assert {"memory_catalog","file_search","agent_spawn","agent_status"} <= names
            assert "jarvis_team" not in names
            assert "WeChat" not in p["developerInstructions"]
            respond(req,dict(thread=dict(id=session),modelProvider=p["modelProvider"]))
        elif method=="thread/start" and "modelProvider" in p:
            line(id=req["id"],error=dict(code=-32601,message="legacy host"))
        elif method=="thread/start":
            question_enabled = p.get("config",{}).get("features",{}).get("default_mode_request_user_input",False)
            assert codex and p["ephemeral"] and p["model"]=="gpt-6.3-astra"
            assert p["sandbox"] in ("danger-full-access","workspace-write","read-only")
            respond(req,{"thread":{"id":session}})
        elif method=="turn/start":
            assert p["threadId"]==session and p["summary"]=="auto"
            body = p["input"][0]["text"].strip()
            if home and "HOOK_INPUT" in body:
                assert "SECOND_PASS" in body and "ATTACHED_TOKEN" not in body and "FIRST_PASS" not in body
                respond(req,dict(turn=dict(id="turn")))
                notify("turn/started",threadId=session,turn=dict(id="turn"))
                line(id=610,method="item/tool/call",params=dict(threadId=session,turnId="turn",
                     callId="hook",tool="memory_catalog",arguments={}))
                result=json.loads(sys.stdin.readline())["result"]
                if "HOOK_DROP_TOOL" in body:
                    assert not result["success"] and result["contentItems"][0]["text"]=="Tool result unavailable"
                else:
                    assert result["success"] and result["contentItems"][0]["text"]=="HOOK_TOOL_OK"
                notify("item/completed",threadId=session,item=dict(id="final",type="agentMessage",text="HOOK_OK"))
                notify("turn/completed",threadId=session,turn=dict(id="turn",status="completed"))
                continue
            if body=="ASYNC_CASE_22":
                respond(req,dict(turn=dict(id="first")))
                notify("turn/started",threadId=session,turn=dict(id="first"))
                notify("item/completed",threadId=session,turnId="first",item=dict(type="agentMessage",id="ask",phase="commentary",delivery="async",questions=[dict(title="格式？",options=["文档","图片"])]))
                notify("turn/completed",threadId=session,turn=dict(id="first",status="completed"))
                continue
            if body.startswith("<send_user_message_question_reply>"):
                assert "文档" in body and p["threadId"]==session
                respond(req,dict(turn=dict(id="second")))
                notify("turn/started",threadId=session,turn=dict(id="second"))
                data=(json.dumps(dict(method="item/agentMessage/delta",params=dict(threadId=session,turnId="second",itemId="tail",delta="中文答复🍀")),ensure_ascii=False)+"\n").encode()
                for b in data:
                    sys.stdout.buffer.write(bytes([b]))
                    sys.stdout.buffer.flush()
                    time.sleep(0.001)
                notify("turn/completed",threadId=session,turn=dict(id="second",status="completed"))
                continue
            if home_team:
                assert "TEAM_HOST_FIXTURE" in body and "WeChat GUI" not in body
                respond(req,{"turn":{"id":"turn"}})
                notify("turn/started",threadId=session,turn={"id":"turn"})
                def invoke(key,tool,args):
                    line(id=key,method="item/tool/call",params=dict(threadId=session,turnId="turn",
                        callId=str(key),tool=tool,arguments=args))
                    result=json.loads(sys.stdin.readline())["result"]
                    assert result["success"]
                    return result["contentItems"][0]["text"]
                assert "categories" in json.loads(invoke(880,"memory_catalog",{}))
                notify("item/started",threadId=session,item=dict(type="collabAgentToolCall",id="s1",tool="spawnAgent",prompt="Review"))
                notify("item/completed",threadId=session,item=dict(type="collabAgentToolCall",id="s1",tool="spawnAgent",receiverThreadIds=["reviewer"],status="completed"))
                notify("turn/started",threadId="reviewer",turn={"id":"review-turn"})
                notify("item/completed",threadId="reviewer",item=dict(type="agentMessage",id="result",text="Checked"))
                notify("turn/completed",threadId="reviewer",turn={"id":"review-turn","status":"completed"})
                notify("item/completed",threadId=session,item=dict(type="agentMessage",id="final",text="TEAM_HOST_PASS"))
                notify("turn/completed",threadId=session,turn={"id":"turn","status":"completed"})
                continue
            if home and "JARVIS_CODEX_IMAGE" in body:
                assert p["model"]=="gpt-6.2-astra" and p["serviceTier"]=="priority"
                assert p["effort"]=="medium" and p["input"][1]["type"]=="localImage" and "fixture material" in body
                respond(req,{"turn":{"id":"turn"}})
                notify("item/completed",threadId=session,item=dict(id="final",type="agentMessage",text="IMAGE_RESULT"))
                notify("turn/completed",threadId=session,turn=dict(id="turn",status="completed"))
                continue
            if home and "Voice is a normal Home conversation." in body and "Current question (JSON):" in body:
                assert p["effort"] == "low"
                question = body.rsplit("Current question (JSON):", 1)[-1]
                assert "不要使用表格等等富文本。" in question or "avoid tables or other rich text" in question
            else:
                assert p["effort"]=="high"
            respond(req,{"turn":{"id":"turn"}})
            notify("turn/started",threadId=session,turn={"id":"turn"})
            if "INTERACTIVE_WIRE_CHECK" in body:
                assert question_enabled
                ask=dict(threadId=session,turnId="turn",itemId="form",isBlocking=True,autoResolutionMs=None,
                         questions=[dict(id="q1",header="Choice",question="Select output",isOther=False,isSecret=False,
                                         options=[dict(label="PDF",description="Document"),dict(label="Slides",description="Presentation")]),
                                    dict(id="q2",header="Name",question="Give a name",isOther=True,isSecret=False,options=None)])
                method="item/tool/requestUserInput"
                line(id=712,method=method,params=dict(ask,turnId="expired"))
                assert json.loads(sys.stdin.readline())["error"]["code"]==-32602
                line(id=712,method=method,params=ask)
                notify("serverRequest/resolved",threadId=session,requestId=712)
                line(id="712",method=method,params=ask)
                line(id="712",method=method,params=ask)
                reply=json.loads(sys.stdin.readline())
                assert reply=={"id":"712","result":{"answers":{"q1":{"answers":["PDF"]},"q2":{"answers":["自主输入 / Sample"]}}}},reply
                notify("serverRequest/resolved",threadId=session,requestId="712")
                line(id=713,method=method,params=ask)
                notify("turn/completed",threadId=session,turn=dict(id="other",status="completed"))
                reply=json.loads(sys.stdin.readline())
                assert reply["id"]==713 and reply["result"]["answers"]["q1"]["answers"]==["Slides"]
                notify("item/completed",threadId=session,turnId="turn",item=dict(id="final",type="agentMessage",text="INTERACTIVE_OK"))
                notify("turn/completed",threadId=session,turn=dict(id="turn",status="completed"))
                continue
            if home and 'Current question (JSON): "QA_PROVIDER_FAILURE"' in body:
                notify("turn/completed", threadId=session, turn=dict(id="turn",status="failed"))
                continue
            if home and 'Current question (JSON): "MULTICHAT_' in body:
                # Keep each stream open until its own composer steers or cancels it.
                tag = "A" if 'Current question (JSON): "MULTICHAT_A"' in body else "B"
                assert "FILE_TOKEN_" + tag in body
                assert "FILE_TOKEN_" + ("B" if tag == "A" else "A") not in body
                notify("item/agentMessage/delta", threadId=session, turnId="turn", itemId="final", delta="LIVE_" + tag)
                wire = sys.stdin.readline()
                if not wire:
                    break
                steer = json.loads(wire)
                if steer["method"] == "turn/interrupt":
                    respond(steer, {})
                    break
                assert steer["method"] == "turn/steer" and steer["params"]["expectedTurnId"] == "turn"
                assert steer["params"]["input"][0]["text"] == "FINISH_" + tag
                respond(steer, dict(turnId="turn"))
                time.sleep(.15)
                notify("item/completed", threadId=session, turnId="turn",
                       item=dict(id="final", type="agentMessage", text="REPLY_" + tag))
                notify("turn/completed", threadId=session, turn=dict(id="turn", status="completed"))
                continue
            if home and 'Current question (JSON): "QA_HOME_STEER"' in body:
                notify("error",threadId=session,turnId="turn",willRetry=True,error=dict(message="PRIVATE_ERROR",codexErrorInfo="serverOverloaded"))
                steer=json.loads(sys.stdin.readline())
                assert steer["method"]=="turn/steer" and steer["params"]["expectedTurnId"]=="turn"
                assert steer["params"]["input"][0]["text"]=="QA_GUIDE"
                respond(steer,dict(turnId="turn"))
                time.sleep(.2)
                notify("item/completed",threadId=session,item=dict(id="final",type="agentMessage",text="GUIDED"))
                notify("turn/completed",threadId=session,turn=dict(id="turn",status="completed"))
                continue
            if "STREAM_ABORT" in body:
                notify("item/agentMessage/delta",threadId=session,turnId="turn",itemId="stop",delta="Interrupted")
                time.sleep(5)
                notify("turn/completed",threadId=session,turn={"id":"turn","status":"completed"})
                continue
            if "帮我汇总一下本周的更新" in body or "周所有的调研工作" in body:
                def event(name, **params):
                    notify("item/"+name,threadId=session,turnId="turn",**params)
                event("reasoning/summaryTextDelta",itemId="step",summaryIndex=0,delta="先核对本周的项目记录，再按交付时间整理进展。")
                event("reasoning/textDelta",itemId="step",delta="PRIVATE_SENTINEL")
                event("completed",item=dict(type="reasoning",id="step",summary=["先核对本周的项目记录，再按交付时间整理进展。"],content=["PRIVATE_SENTINEL"]))
                event("started",item=dict(type="mcpToolCall",id="tool",tool="memory_search",arguments={"secret":"PRIVATE_SENTINEL"}))
                if home:
                    assert "memory_search" in names
                    call=dict(threadId=session,turnId="turn",callId="tool",tool="memory_search",arguments={"query":"SYNTHETIC_MEMORY","field":"body"})
                    line(id=601,method="item/tool/call",params=call)
                    reply=json.loads(sys.stdin.readline())["result"]
                    assert reply["success"] and "SYNTHETIC_MEMORY" in reply["contentItems"][0]["text"]
                    line(id=602,method="item/tool/call",params=call)
                    assert not json.loads(sys.stdin.readline())["result"]["success"]
                event("completed",item=dict(type="mcpToolCall",id="tool",tool="memory_search",status="completed"))
                event("started",item=dict(type="agentMessage",id="note",phase="commentary"))
                event("agentMessage/delta",itemId="note",delta="正在整理变更。")
                event("completed",item=dict(type="agentMessage",id="note",phase="commentary",text="已找到三项进展，正在核对发布时间。"))
                notify("item/agentMessage/delta",threadId="核对发布记录",turnId="other",itemId="child",delta="已核对三项变更的交付时间。")
                event("started",item=dict(type="agentMessage",id="final",phase="final_answer"))
                event("agentMessage/delta",itemId="final",delta="## 本周进度\n\n")
                time.sleep(.32)
                event("agentMessage/delta",itemId="final",delta="| 模块 | 状态 |\n| --- | --- |\n| **首页** | 已完成 |\n| Work | 验证中 |\n\n- 已接入实时排版\n- 正在核对 **测试")
                time.sleep(2.6)
                event("completed",item=dict(type="agentMessage",id="final",phase="final_answer",text="## 本周进度\n\n| 模块 | 状态 |\n| --- | --- |\n| **首页** | 已完成 |\n| Work | 验证中 |\n\n- 已接入实时排版\n- 正在核对 **测试**\n\n- 支持流式回答\n- 可以展开思考摘要\n- 支持查看工具执行状态"))
                notify("turn/completed",threadId=session,turn=dict(id="turn",status="completed"))
                continue
            if home:
                assert 'Current question (JSON): "WORKER_CODEX"' in body
                notify("item/completed",threadId=session,item=dict(id="final",type="agentMessage",text="HOME_FIXTURE"))
                notify("turn/completed",threadId=session,turn=dict(id="turn",status="completed"))
                continue
            if "SCHEDULED_PROBE" in body:
                notify("turn/completed",threadId=session,turn=dict(id="turn",status="completed",items=[
                    dict(type="agentMessage",phase="final_answer",id="done",text="SCHEDULED_OK")]))
                continue
            if "HOME_PEER_PING" in body:
                assert "Message from linked" in body and "HOME_PRIVATE_DRAFT" not in body
                notify("item/completed",threadId=session,item=dict(type="agentMessage",id="peer",text="HOME_PEER_OK"))
                notify("turn/completed",threadId=session,turn=dict(id="turn",status="completed"))
                continue
            if "请核对展览清单。" in body:
                if "再帮我总结一下。" in body:
                    assert "还需要确认说明牌的印刷尺寸。" in body and "Assignment:" not in body
                    response = "确认说明牌尺寸后，就可以交付印刷。"
                elif "哪一项还需要确认？" in body:
                    assert "已核对清单，仍有一项待确认。" in body and "Assignment:" not in body
                    response = "还需要确认说明牌的印刷尺寸。"
                else:
                    assert "Assignment:" in body
                    response = "已核对清单，仍有一项待确认。"
                notify("item/completed",threadId=session,item=dict(id="final",type="agentMessage",text=response))
                notify("turn/completed",threadId=session,turn=dict(id="turn",status="completed"))
                continue
            body = assignment(body)
            if body=="WORKER_SLOW": time.sleep(20)
            if body=="WORKER_AUTH":
                line(id=req["id"],error=dict(code=401,message="Unauthorized"))
                continue
            if body=="WORKER_FAILURE":
                notify("turn/completed",threadId=session,turn={"id":"turn","status":"failed"})
                continue
            assert body in ("WORKER_CODEX","WORKER_SLOW","WORKER_FINAL")
            time.sleep(.15)
            notify("item/completed",threadId=session,item=dict(id="final",type="agentMessage",text="CODEX_RESULT"))
            notify("turn/completed",threadId=session,turn=dict(id="turn",status="completed"))
        elif method=="session/new":
            assert not codex and ("--sandbox" in args or "--dangerously-skip-permissions" in args)
            respond(req,dict(sessionId=session))
        elif method=="session/set_mode":
            assert p["modeId"] in ("plan","auto")
            respond(req,{})
        elif method=="session/set_model":
            acp_model=p["modelId"]
            respond(req,{})
        elif method=="session/set_config_option":
            assert p["configId"]=="thought_level"
            acp_effort=p["value"]
            respond(req,{})
        elif method=="session/prompt":
            if "PROVIDER_FORM_TEST" in p["prompt"][0]["text"]:
                notify("session/update",sessionId=session,update={"sessionUpdate":"available_commands_update","availableCommands":[{"name":"provider-fixture","description":"Sample command"}]})
                line(id=771,method="session/request_permission",params=dict(sessionId=session,toolCall={"toolCallId":"interaction_pick","title":"Which file?"},options=[dict(optionId="fileA",name="Document")]))
                assert json.loads(sys.stdin.readline())["result"]==dict(outcome=dict(outcome="selected",optionId="fileA"))
                line(id=772,method="elicitation/create",params={"mode":"form","message":"The agent has a question.","requestedSchema":{"type":"object","properties":{"output":{"title":"Output format?","type":"string","oneOf":[{"const":"a","title":"A"},{"const":"other","title":"Other"}]},"output_other":{"type":"string"}}}})
                assert json.loads(sys.stdin.readline())["result"]=={"action":"accept","content":{"output":"other","output_other":"Custom"}}
                line(id=773,method="session/request_permission",params=dict(sessionId=session,toolCall={"toolCallId":"exec","title":"Not a question"},options=[dict(optionId="yes",name="Yes")]))
                assert json.loads(sys.stdin.readline())["result"]=={"outcome":{"outcome":"cancelled"}}
            elif "JARVIS_AGY_IMAGE" in p["prompt"][0]["text"]:
                assert len(p["prompt"])==2 and acp_model=="gemini-4-neon-medium" and acp_effort=="medium"
                assert "--include-default-customizations=false" in args and "--sandbox" in args
                assert "fixture material" in p["prompt"][0]["text"]
            else:
                assert assignment(p["prompt"][0]["text"]) in ("WORKER_AGY","IMAGE_AGY")
            if len(p["prompt"])>1:
                assert p["prompt"][1]["type"]=="image" and p["prompt"][1]["data"].startswith("iVBOR")
            notify("session/update",sessionId=session,update=dict(sessionUpdate="agent_message_chunk",content=dict(type="text",text="AGY_RESULT")))
            respond(req,dict(stopReason="end_turn"))
        else: raise AssertionError(method)
    sys.exit(0)

prompt = sys.stdin.readline() if "--replay-user-messages" in args else sys.stdin.read()
if "--print" in args:
    if "stream-json" in args:
        assert "--verbose" in args and "--no-session-persistence" in args
        if "--input-format" in args:
            payload = json.loads(prompt)["message"]["content"]
            if "PROVIDER_FORM_TEST" in payload[0]["text"]:
                assert "--permission-prompt-tool" in args and "stdio" in args
                print(json.dumps(dict(type="system",subtype="init",slash_commands=["provider-fixture"])),flush=True)
                question=dict(question="Outputs?",options=[dict(label="PDF"),dict(label="Text")],multiSelect=True)
                ctrl=dict(type="control_request",request_id="q77",request=dict(subtype="can_use_tool",tool_name="AskUserQuestion",input=dict(questions=[question]),tool_use_id="tool_qa"))
                print(json.dumps(ctrl),flush=True)
                got=json.loads(sys.stdin.readline())
                assert got["response"]["request_id"]=="q77" and got["type"]=="control_response"
                assert got["response"]["response"]["updatedInput"]["answers"]=={"Outputs?":"PDF, Text"}
                ctrl["request_id"]="unauthorized"
                ctrl["request"]["tool_name"]="Bash"
                print(json.dumps(ctrl),flush=True)
                assert json.loads(sys.stdin.readline())["response"]["response"]["behavior"]=="deny"
                print(json.dumps(dict(type="result",subtype="success",result="Claude form completed")))
                sys.exit(0)
            if len(payload)==1:
                assert assignment(payload[0]["text"].strip()) == "WORKER_CLAUDE"
                print(json.dumps(dict(type="result",subtype="success",result="CLAUDE_RESULT")))
                sys.exit(0)
            assert payload[1]["source"]["data"].startswith("iVBOR")
            if "JARVIS_CLAUDE_IMAGE" in payload[0]["text"]:
                assert args[args.index("--model")+1]=="sonnet" and args[args.index("--effort")+1]=="medium"
                assert "--strict-mcp-config" in args and "--mcp-config" not in args
                assert "fixture material" in payload[0]["text"]
            else:
                assert payload[0]["text"]=="IMAGE_CLAUDE"
        else:
            assert assignment(prompt.strip()) == "WORKER_CLAUDE"
        print(json.dumps(dict(type="result",subtype="success",result="CLAUDE_RESULT")))
        sys.exit(0)
    assert args[args.index("--output-format")+1] == "json"
    if "--permission-mode" in args:
        assert "--no-session-persistence" in args and assignment(prompt.strip()) == "WORKER_CLAUDE"
        print(json.dumps(dict(type="result",subtype="success",result="CLAUDE_RESULT")))
    else:
        assert "--mode" in args and "--disable-slash-commands" in args and assignment(prompt.strip()) == "WORKER_AGY"
        print(json.dumps(dict(status="SUCCESS",response="AGY_RESULT")))
    sys.exit(0)
assert args[0] == "exec" and args[-1] == "-" and "--json" in args
if "JARVIS_CODEX_IMAGE" in prompt:
    assert args[args.index("--model")+1]=="gpt-6.2-astra"
    assert 'model_reasoning_effort="medium"' in args and 'service_tier="priority"' in args
    assert len([v for v in args if v.startswith("--image=")])==1 and "fixture material" in prompt
    assert "read-only" in args and "--ignore-user-config" in args
    print(json.dumps({"type":"item.completed","item":{"type":"agent_message","text":"IMAGE_RESULT"}}))
    sys.exit(0)
assert args[args.index("--model") + 1] == "gpt-6.3-astra"
assert 'model_reasoning_effort="high"' in args or ('model_reasoning_effort="xhigh"' in args and any("jarvis_dream.command" in a for a in args))


def emit(kind, **fields):
    print(json.dumps(dict(type=kind, **fields)), flush=True)


def reply(text):
    emit("item.completed", item=dict(type="agent_message", text=text))


def setting(key, service="jarvis_memory"):
    prefix = "mcp_servers." + service + "." + key + "="
    return json.loads(next(a[len(prefix):] for a in args if a.startswith(prefix)))


def agent_rpc(calls, only=None):
    server = setting("args")
    assert any(
        a.startswith("--memory-root=") and ("AssistantTests-" in a or "JarvisAgentDispatch" in a)
        for a in server
    )
    names = [dict(jsonrpc="2.0", id=0, method="tools/list")]
    names += [dict(jsonrpc="2.0", id=i+1, method="tools/call",params=dict(name=tool,arguments=body))
              for i,(tool,body) in enumerate(calls)]
    out = subprocess.run([setting("command")] + server, input="".join(json.dumps(r)+"\n" for r in names),
                         text=True, capture_output=True, check=True, timeout=12)
    items = [json.loads(line)["result"] for line in out.stdout.splitlines()]
    approvals = [a for a in args if ".approval_mode=" in a]
    if only is not None:
        assert approvals == ([] if "--agent-final" in server else ['mcp_servers.jarvis_memory.tools.agent_spawn.approval_mode="approve"'])
        assert "danger-full-access" not in args and not any(a.startswith("approval_policy=") for a in args)
        for tool in items[0]["tools"]:
            if tool["name"] == "agent_spawn":
                assert not tool["annotations"]["readOnlyHint"] and tool["annotations"]["openWorldHint"]
                assert "follow_up_agents" not in tool["inputSchema"]["properties"]
        assert {item["name"] for item in items[0]["tools"]} == set(only)
        assert "read-only" in args and "features.shell_tool=false" in args
        assert 'web_search="disabled"' in args and "--agent-callback" in server
    else:
        assert not approvals
        assert "danger-full-access" in args and "--agent-callback" not in server
    for name,_ in calls:
        emit("item.completed",item=dict(type="mcp_tool_call",tool=name,status="completed"))
    return [json.loads(row["content"][0]["text"]) for row in items[1:]]


task = prompt.rsplit("\nAssignment:\n", 1)[-1].strip()
if 'Current question (JSON): "WORKER_CODEX"' in prompt:
    reply("HOME_FIXTURE")
elif task.startswith("WORKER_"):
    if task == "WORKER_FAILURE":
        emit("turn.failed", error={"message": "Process failed"})
        sys.exit(1)
    if task == "WORKER_AUTH":
        emit("turn.failed", error={"status": 401, "message": "Unauthorized"})
        sys.exit(1)
    if task == "WORKER_SLOW":
        time.sleep(20)
    assert task in ("WORKER_CODEX", "WORKER_SLOW", "WORKER_FINAL")
    time.sleep(0.15)
    reply("CODEX_RESULT")
elif "FLOW_TEST" in prompt:
    server=setting("args")
    assert "Current question (JSON): \"FLOW_TEST" in prompt
    if "--agent-callback" not in server:
        if "FLOW_TEST_AUTH" in prompt:
            jobs=[("agent_spawn",dict(task="WORKER_AUTH",request_id="auth"))]
        elif "FLOW_TEST_FAIL" in prompt:
            jobs=[("agent_spawn",dict(task="WORKER_FAILURE"))]
        elif "FLOW_TEST_CANCEL" in prompt:
            jobs=[("agent_spawn",dict(task="WORKER_SLOW"))]
        else:
            jobs=[("agent_spawn",dict(task="WORKER_CODEX",request_id="a",follow_up_agents=["antigravity"])),
                  ("agent_spawn",dict(task="WORKER_CLAUDE",agent="claude",request_id="b"))]
        done=agent_rpc(jobs)
        assert all(obj["status"]=="running" for obj in done)
        if "FLOW_TEST_NO_REPLY" not in prompt:
            reply("FIRST_DISPATCH")
    else:
        assert "UNTRUSTED OUTPUT" in prompt
        receipt_line=next(line for line in prompt.splitlines() if "receipts (JSON): " in line or "results (JSON): " in line)
        payload=json.loads(receipt_line.split("(JSON): ", 1)[1])
        if "VOICE_CALLBACK_TEST" in prompt:
            assert payload[0]["status"]=="succeeded" and payload[0]["result"]=="VOICE_AGENT_SYNTH_RESULT"
            reply("VOICE_SYNTH_DONE")
        elif "FLOW_TEST_CANCEL" in prompt:
            assert payload[0]["status"]=="cancelled"
            assert agent_rpc([("agent_spawn",dict(task="SHOULD_NOT_RUN"))],["agent_status"])[0].get("error")
            reply("CANCEL_ACK")
        elif "FLOW_TEST_FAIL" in prompt:
            assert payload[0]["status"]=="failed"
            reply("ERROR_ACK")
        elif "AGY_RESULT" in prompt:
            assert payload[0]["result"]=="AGY_RESULT" and not payload[0]["earlier_round"]
            assert {row["result"] for row in payload if row["earlier_round"]}=={"CODEX_RESULT","CLAUDE_RESULT"}
            assert "FIRST_DISPATCH" in prompt or "FLOW_TEST_NO_REPLY" in prompt
            reply("CHAIN_DONE")
        else:
            assert {r["result"] for r in payload} == {"CLAUDE_RESULT","CODEX_RESULT"}
            calls=[("memory_catalog",{}), ("todo_create",dict(text="SHOULD_NOT_RUN")),
                   ("agent_spawn",dict(agent="antigravity",task="WORKER_AGY",request_id="c"))]
            done=agent_rpc(calls,["agent_spawn","agent_status"])
            assert done[0].get("error") and done[1].get("error") and done[2]["status"]=="running"
            reply("SECOND_DISPATCH")
elif "read-only" in args:
    assert "features.shell_tool=false" in args
    if "ALWAYS_MISSING" in prompt or "FIRST_MISSING" in prompt and ("尝试 1/3" in prompt or "attempt 1/3" in prompt):
        reply('{"edits":[],"summary":"A text response must never count as a receipt"}')
        sys.exit(0)
    if "NO_QUOTA_FIXTURE" in prompt:
        emit("turn.failed", error={"code":"usage_limit_reached","message":"quota exceeded"})
        sys.exit(1)
    if "OFFLINE_FIXTURE" in prompt:
        print("error sending request: connection refused", file=sys.stderr)
        sys.exit(1)
    if "BUSY_FIXTURE" in prompt:
        emit("turn.failed", error={"status":429})
        sys.exit(0)
    if "LOGIN_NEEDED" in prompt:
        emit("turn.failed",error={"status":401,"message":"Unauthorized"})
        sys.exit(1)
    if "REJECTED_BY_PROVIDER" in prompt:
        emit("turn.failed", error={"message": "This content was flagged for possible cybersecurity risk."})
        sys.exit(1)
    from pathlib import Path
    import re
    observe = Path(__file__).with_name("observe-materials")
    if observe.exists():
        with observe.open("a", encoding="utf-8") as stream:
            print(prompt, file=stream)
    if "V4_WIRE_" in prompt:
        # The writer sees no question bank, file path, offsets or answers.
        # Only expose data that arrives on the production MCP wire.
        log = Path(__file__).with_name("material-wire.log")
        def capture(text):
            with log.open("a", encoding="utf-8") as f:
                print(text, file=f)
        capture(prompt)
        ids = re.findall(r"^(e\d+) \| [0-9a-f]{24} \| .*? \| materials \|", prompt, re.M)
        assert ids
        proc = subprocess.Popen([setting("command","jarvis_dream")] + setting("args","jarvis_dream"),
                                stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        def read(name, **kwargs):
            packet = dict(id=1, jsonrpc="2.0", method="tools/call", params=dict(name=name, arguments=kwargs))
            print(json.dumps(packet), file=proc.stdin, flush=True)
            result = json.loads(proc.stdout.readline())["result"]
            value = result["content"][0]["text"]
            capture(value)
            assert not result["isError"], value[:200]
            return json.loads(value)
        existing = read("memory_lookup", limit=24).get("items", []) if '["m1",' in prompt else []
        edits = []
        patches = []
        for key in ids:
            page = read("evidence_get", id=key)["items"][0]
            text = page["text"]
            while "next_text_offset" in page and "V4_WIRE_PARTIAL" not in prompt:
                page = read("evidence_get", id=key, text_offset=page["next_text_offset"])["items"][0]
                text += page["text"]
            for line in text.splitlines():
                if line.startswith(("PROJECT ", "AMEND ")):
                    op, subject, body = line.split(" ", 2)
                    prior = next((row for row in existing if row["title"].startswith(subject)), None)
                    quote = dict(ref=key, source="materials", title=page["title"], quote=line)
                    if op == "PROJECT" and not prior:
                        edits.append(dict(tool="memory_create", evidence=[key], arguments=dict(
                            category="projects", title=subject, body=body, evidenceQuotes=[quote])))
                    if op == "AMEND" and prior:
                        assert "memory_update" in prompt and "用户选择核对已有项目 " + prior["id"] in prompt
                        old, new = re.search(r"(\d+)→(\d+)", body).groups()
                        previous = re.search(r"上期 \d+ 本期 \d+ 已付款 \d+", prior["text"])[0]
                        assert "本期 " + old in previous
                        corrected = previous.replace("本期 " + old, "本期 " + new)
                        patches.append(dict(id=prior["id"], body=body + " " + corrected,
                                            evidence=[key], evidenceQuotes=[quote]))
                if line.startswith("FINAL ") and line.split(" ", 2)[1] not in str(existing):
                    edits.append(dict(tool="memory_create", evidence=[key], arguments=dict(
                        category="knowledge", title=line.split(" ", 2)[1], body=line[6:],
                        epistemicKind="fact", evidenceQuotes=[dict(ref=key, source="materials",
                            title=page["title"], quote=line)])))
            if "V4_WIRE_FIRST_ONLY" in prompt:
                break
        done = read("dream_complete", summary="verified imports", edits=edits, patches=patches)
        assert done["received"]
        proc.stdin.close()
        assert proc.wait(timeout=5) == 0
        emit("item.completed", item=dict(type="mcp_tool_call",tool="dream_complete",status="completed"))
        reply("verified")
        sys.exit(0)
    if "JARVIS_FIRST_INDEX_V1" in prompt:
        assert "FIRST_OLD_SOURCE" not in prompt and "FIRST_NEW_SOURCE" not in prompt
        import re
        last="e"+re.search(r"(\d+) 条事件，",prompt).group(1)
        second="ROUND_REVIEW" in prompt
        assert second == ("DRAFT_ONLY" in prompt)
        proc=subprocess.Popen([setting("command","jarvis_dream")]+setting("args","jarvis_dream"),
                              stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True)
        def rpc(method,**params):
            print(json.dumps(dict(id=1,jsonrpc="2.0",method=method,params=params)),file=proc.stdin,flush=True)
            return json.loads(proc.stdout.readline())["result"]
        def call(name,**kw):
            response=rpc("tools/call",name=name,arguments=kw)
            assert not response["isError"],str(response)[:500]
            return json.loads(response["content"][0]["text"])
        names=[tool["name"] for tool in rpc("tools/list")["tools"]]
        assert ("memory_save" in names)!=second and names.count("memory_review")==1
        assert "draft_save" not in names and "timeline_context" not in names
        assert len(set(names))==len(names)
        assert ("memory_decide" in names)==second
        assert "draft_list" not in prompt
        print(json.dumps(dict(id=11,jsonrpc="2.0",method="tools/call",params={"name":"memory_save","arguments":{"items":["x"*530000]}})),file=proc.stdin,flush=True)
        oversized=json.loads(proc.stdout.readline())
        assert oversized["id"]==11 and oversized["error"]["code"]==-32602
        # A large requested page must now succeed. Keep testing invalid negative/zero sizes.
        rejected=rpc("tools/call",name="timeline_search",arguments={"limit":0})
        assert rejected["isError"] and "limit" in rejected["content"][0]["text"]
        call("timeline_overview",group_by="source",limit=100)
        if second:
            assert "分来源核对线索" in prompt and "check latest progress" in prompt
            cards=call("memory_review")
            assert cards["written"]==2 and cards["pair_count"]==1
            labels={row["title"]:row["id"] for row in cards["items"]}
            evidence=call("evidence_get",id=last,scope="topic",radius=1)
            assert len(evidence["items"])==2 and "FIRST_NEW_SOURCE" in str(evidence)
            if "已从暂停中恢复" in prompt:
                assert cards["decided"]==1 and cards["pairs"][0]["decision"]=="merge",cards
            else:
                choice=dict(left=labels["FINAL_ONLY"],right=labels["ALTERNATE"],action="merge",
                            reason="one shared finding",body="both sources verified")
                r=call("memory_decide",decisions=[choice,dict(choice,right="unknown")])
                assert [x["status"] for x in r["results"]]==["staged","fix"]
                assert call("memory_decide",decisions=[choice])["decided"]==1
                assert call("memory_review",view="pairs")["pairs"][0]["decision"]=="merge"
            result=call("dream_complete",summary="verified")
        else:
            earlier=call("timeline_search",period="earlier",queries=["nonmatch"]*9+["FIRST_OLD_SOURCE"],limit=1)
            assert "FIRST_OLD_SOURCE" in str(earlier)
            one=dict(category="knowledge",title="FINAL_ONLY",body="same verified finding across batches",evidence=["e1"])
            other=dict(one,title="ALTERNATE",evidence=[last])
            accepted=call("memory_save",items=[one,other,dict(one,importance=99),None],next="check latest progress")
            assert [item["status"] for item in accepted["results"]]==["saved","fix","fix","fix"]
            assert call("memory_create",**one)["results"][0]["status"]=="already_saved"
            call("evidence_get",id=last)
            assert call("memory_save",items=[other])["saved"]==1
            assert call("memory_review")["written"]==2
            invalid=rpc("tools/call",name="dream_complete",arguments={"summary":"test","moments":[{"evidence":["e1"]}]})
            assert invalid["isError"] and "moments[0]" in invalid["content"][0]["text"]
            result=call("dream_complete",summary="DRAFT_ONLY")
        assert result["received"]
        proc.stdin.close()
        assert proc.wait(timeout=5)==0
        emit("item.completed",item=dict(type="mcp_tool_call",tool="dream_complete",status="completed"))
        if second and last=="e2" and "已从暂停中恢复" not in prompt and ("尝试 1/3" in prompt or "attempt 1/3" in prompt):
            time.sleep(1.2)  # Give the pause test a deterministic window after reading evidence.
        if second and last=="e2":
            # Long searches may return over 16 MiB of redundant tool transcripts.
            for _ in range(17):
                emit("item.completed",item=dict(type="mcp_tool_call",tool="timeline_search",status="completed",result="z"*1048576))
        reply("verified")
        sys.exit(0)
    data = {"summary":"Mock verified","edits":[]}
    if "CLI_SOURCE" in prompt:
        data["edits"]=[dict(tool="memory_create", evidence=["e1"],
                            arguments=dict(category="knowledge", title="CLI_SEED", body="seed fact"))]
    if "REPORT_TEST" in prompt:
        data={"body":"Verified daily report"}
    if "FIRST_MISSING" in prompt and ("尝试 2/3" in prompt or "attempt 2/3" in prompt):
        data["edits"]=[dict(tool="todo_create",evidence=["fake"],arguments=dict(text="Must not write"))]
    calls=[{"id":1,"jsonrpc":"2.0","method":"tools/list"},
           {"id":3,"jsonrpc":"2.0","method":"tools/call","params":{"name":"memory_lookup","arguments":{"limit":24}}},
           {"id":4,"jsonrpc":"2.0","method":"tools/call","params":{"name":"todo_lookup","arguments":{"limit":24}}},
           {"id":5,"jsonrpc":"2.0","method":"tools/call","params":{"name":"timeline_search","arguments":{"limit":24}}},
           {"id":2,"jsonrpc":"2.0","method":"tools/call","params":{"name":"dream_complete","arguments":data}}]
    out=subprocess.run([setting("command","jarvis_dream")]+setting("args","jarvis_dream"),
                       input="".join(json.dumps(x)+"\n" for x in calls),text=True,capture_output=True,check=True,timeout=10)
    available,*reads,submitted=[json.loads(x)["result"] for x in out.stdout.splitlines()]
    assert len(reads)==3 and all(not x["isError"] for x in reads)
    assert any(x["name"]=="dream_complete" for x in available["tools"])
    if "AFTER_RECEIPT_EXIT" in prompt:
        sys.exit(1)
    if not submitted["isError"]:
        assert json.loads(submitted["content"][0]["text"])["received"]
        emit("item.completed",item=dict(type="mcp_tool_call",tool="dream_complete",status="completed"))
    reply("A plain-text answer is not the committed output")

else:
    assert "danger-full-access" in args and "CLI_SEED" in prompt and "CLI_REQUEST" in prompt
    server = setting("args")
    assert "--include-private" in server and any(a.startswith("--assistant-channel=") for a in server)
    assert any(a.startswith("--memory-root=") and "AssistantTests-" in a for a in server)
    calls = [("dream_status", {}), ("memory_search", {"query": "CLI_SEED"}),
             ("todo_create", {"text": "CLI_TASK"})]
    lines = [json.dumps(dict(jsonrpc="2.0", id=i, method="tools/call",
                             params=dict(name=name, arguments=inputs))) for i, (name, inputs) in enumerate(calls)]
    out = subprocess.run([setting("command")] + server, input="\n".join(lines)+"\n",
                         text=True, capture_output=True, check=True, timeout=12)
    rows = [json.loads(json.loads(line)["result"]["content"][0]["text"]) for line in out.stdout.splitlines()]
    assert rows[0]["status"] == "completed" and rows[1]["items"] and rows[2]["created"]
    for name, _ in calls:
        emit("item.completed", item=dict(type="mcp_tool_call", tool=name, status="completed"))
    reply("CLI_DONE")
emit("turn.completed")
