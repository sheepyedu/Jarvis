import AppKit

/// Opt-in integration tests using an empty Jarvis profile and synthetic prompts.
@main @MainActor enum DSHChecks {
    struct Failed:Error { let label:String }
    static func require(_ ok:Bool,_ label:String) throws {
        if !ok {throw Failed(label:label)}
        print("PASS",label)
    }
    static func wait(_ test:()->Bool) async throws {
        for _ in 0..<1600 {
            if test() {return}
            try await Task.sleep(for:.milliseconds(50))
        }
        throw WorkIssue.timeout
    }
    static func main() async {
        WorkPeerMCP.runIfRequested()
        do {try await run()} catch {print("FAIL",error);exit(1)}
    }
    static func run() async throws {
        let fm = FileManager.default
        let home=fm.homeDirectoryForCurrentUser
        guard home.path.contains("JarvisDSHChecks"), let model=ProcessInfo.processInfo.environment["JARVIS_DSH_TEST_MODEL"],
              !model.isEmpty,WorkOptions.valid(model) else{throw WorkIssue.authorization}
        let folder=home.appendingPathComponent("fixture/Workspace")
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        let options=WorkOptions(model:model,effort:"",tier:"")
        let flag=CommandLine.arguments.dropFirst().first ?? "all"
        let all=flag=="all"
        if all || flag=="errors" {
            for (request,detail,expected) in [
                (2,"cannot resolve /PRIVATE/Workspace: permission denied",WorkIssue.dshWorkspace),
                (6,"Authentication failed, invalid API key SECRET_NEVER_LOG",.dshCredentials),
                (6,"ECONNREFUSED http://private.invalid",.dshConnection),
                (6,"HTTP status: 429",.dshQuota),
                (6,"model_not_found",.dshModel),
                (6,"ambiguous failure",.failed)
            ] {
                let rpc=WorkRPC(agent:.dsh,options:.standard(.dsh),access:.restricted,folder:folder,prompt:"no network")
                let error:[String:Any]=["code":-32603,"message":"Internal error","data":["details":detail]]
                rpc.accept(["id":request,"error":error])
                var got:WorkIssue?
                do { _ = try rpc.result() } catch {got=error as? WorkIssue}
                try require(got==expected && rpc.presentation.text.isEmpty && !ChatFailure(expected).message(true).contains(detail),
                            "classified nested ACP failure without leaking provider output: "+String(describing:expected))
            }
            let desktop=WorkDesktopSession()
            desktop.configure(.dsh)
            desktop.folder=folder
            desktop.state = .choose
            desktop.draft="synthetic"
            desktop.send()
            try require(desktop.showingDSHChoice && desktop.draft=="synthetic" && !desktop.busy,
                        "Desktop first send waits for explicit route selection")
            desktop.showingDSHChoice=false
            desktop.selected="synthetic"
            let turn=WorkDesktopSession.Turn(id:UUID(),text:"unsent synthetic test",failure:.dshCredentials,state:.unconfirmed)
            let choice=WorkModel(id:"test/model",name:"Sample")
            desktop.models=[choice]
            desktop.turns[desktop.selected]=[turn]
            desktop.drafts["new:dsh:"+desktop.host.id]="user draft"
            try require(!desktop.recoverDSH(turn,model:choice),"DSH recovery cannot overwrite an existing draft")
            desktop.drafts.removeAll()
            try require(desktop.recoverDSH(turn,model:choice) && desktop.draft==turn.text &&
                        desktop.options.model==choice.id && !desktop.busy && desktop.selected.isEmpty,
                        "Desktop recovery stages a new draft without sending it")
            let later=WorkDesktopSession()
            later.configure(.dsh)
            try require(later.options.model==choice.id && WorkOptions.load(.dsh,.standard,home:true).model.isEmpty,
                        "Desktop preference survives new chats and does not change Home")
            let profile=home.appendingPathComponent("profiles/desktop")
            try fm.createDirectory(at:profile,withIntermediateDirectories:true)
            let patch=profile.appendingPathComponent("cordis.patch.yml")
            let prefix="- id: agent-default-model\n  config:\n    provider: demo\n    model: "
            try (prefix+"sample\n- id: irrelevant").write(to:patch,atomically:true,encoding:.utf8)
            try require(DSHRuntime.desktopHint(at:home)=="demo/sample","only an explicit desktop provider pair is suggested")
            try (prefix+"!!js process.env.UNSAFE").write(to:patch,atomically:true,encoding:.utf8)
            try require(DSHRuntime.desktopHint(at:home)==nil,"ignore expressions in profile hints")
            let automatic=WorkModel(id:"",name:"ACP default",detail:"p1/a")
            let chat=WorkSession()
            chat.update(agent:.dsh,directory:folder)
            chat.choose(automatic)
            try require(chat.options.model=="p1/a" && !chat.configurationLocked,
                        "explicitly picking ACP default pins its concrete route before first send")
            try require(DSHRuntime.explicitID(automatic)=="p1/a" &&
                        DSHRuntime.needsSelection([automatic,WorkModel(id:"p1/a",name:"A"),WorkModel(id:"p2/b",name:"B")]) &&
                        !DSHRuntime.needsSelection([automatic,WorkModel(id:"p1/a",name:"A")]),
                        "multiple ACP providers require an explicit choice")
            let project=home.appendingPathComponent("sessions/public")
            let good=project.appendingPathComponent(UUID().uuidString)
            let bad=project.appendingPathComponent(UUID().uuidString)
            for item in [good,bad] {try fm.createDirectory(at:item,withIntermediateDirectories:true)}
            try Data().write(to:good.appendingPathComponent("session.jsonl"))
            try fm.createSymbolicLink(at:bad.appendingPathComponent("session.jsonl"),withDestinationURL:patch)
            try fm.createSymbolicLink(at:project.appendingPathComponent(UUID().uuidString),withDestinationURL:good)
            let files=try DSHHistory.files(at:home)
            try require(files.count==1 && files[good.lastPathComponent] != nil,
                        "history index accepts canonical tmp aliases but skips symlinked files and sessions")
        }
        if all || flag=="catalog" {
            let models=try await DSHRuntime.catalog()
            try require(models.count>1 && models.contains(where:{$0.id==model}),"ACP provider/model pairs from native profile")
            let cfg:[[String:Any]]=[["id":"model","options":[
                ["value":"[\"p1\",\"same\"]"],["value":"[\"p2\",\"same\"]"]]]]
            try require(DSHRuntime.modelValue("same",in:cfg)==nil && DSHRuntime.modelValue("p1/same",in:cfg)=="[\"p1\",\"same\"]","ambiguous provider names do not silently switch")
            let aggregator:[[String:Any]]=[["id":"model","options":[["value":"[\"aggregate\",\"p1/same\"]"]]]]
            try require(DSHRuntime.modelValue("p1/same",in:aggregator)==nil,"qualified model never falls back to another provider")
            try require(WorkLoginScope.values("dsh",in:["DSH_HOME":"../relative","OPENAI_API_KEY":"synthetic"]).isEmpty,"ignore relative profile and unrelated environment")
            try require(DSHRuntime.channel(for:"deepseek-account/x",name:nil,english:false)?.contains("订阅")==true &&
                DSHRuntime.channel(for:"deepseek-official/x",name:nil,english:true)=="DeepSeek API", "subscription/API route labels")
            try require(DSHRuntime.validSession("session-"+UUID().uuidString) && !DSHRuntime.validSession("../../bad"),"native session identifiers")
            try require(DSHRuntime.permission(.restricted)=="read-only" && DSHRuntime.permission(.workspace)=="workspace-write" &&
                DSHRuntime.permission(.full)=="danger-full-access", "access presets")
        }
        if all || flag=="limited" {
            let rpc=WorkRPC(agent:.dsh,options:options,access:.restricted,folder:folder,prompt:"Use no tools. Reply exactly DSH_LIMITED_OK.")
            rpc.dshNoLocalTools=true
            rpc.protectedRoot=home.appendingPathComponent("fixture")
            let (_,tmp)=try DSHRuntime.arguments(input:["acp"],driver:rpc)
            defer{if let tmp{try? fm.removeItem(at:tmp)}}
            guard let tmp else {throw WorkIssue.failed}
            let rules=try String(contentsOf:tmp.appendingPathComponent("scope.yml"),encoding:.utf8)
            try require(["tool-web","tool-bash","tool-pwsh","tool-fs","tool-subagent","tool-workflow"].allSatisfy{
                rules.contains("- id: "+$0+"\n  disabled: true\n")
            } && rules.contains("mode: read-only"),"limited Home profile denies built-in local tools")
            _ = try await WorkBridge.invoke("dsh",["acp"],at:folder,timeout:55,driver:rpc)
            try require(try rpc.result().contains("DSH_LIMITED_OK"),"real chat through restricted Home overlay")
        }
        if all || flag=="invalid" {
            let missing=WorkOptions(model:"unconfigured-test-provider/absent",effort:"",tier:"")
            let rpc=WorkRPC(agent:.dsh,options:missing,access:.restricted,folder:folder,prompt:"Do not reply.")
            rpc.protectedRoot=home.appendingPathComponent("fixture")
            var refused=false
            do {
                _ = try await WorkBridge.invoke("dsh",["acp"],at:folder,timeout:18,driver:rpc)
                _ = try rpc.result()
            } catch WorkIssue.dshModel {refused=true}
            try require(refused && rpc.presentation.text.isEmpty,"missing model rejected without reply or automatic failover")
        }
        if all || flag=="steer" {
            let rpc=WorkRPC(agent:.dsh,options:options,access:.restricted,folder:folder,prompt:"No tools. Write 70 long lines of text about geography.")
            rpc.protectedRoot=home.appendingPathComponent("fixture")
            let task=Task {try await WorkBridge.invoke("dsh",["acp"],at:folder,timeout:65,driver:rpc)}
            try await wait {rpc.canGuide || rpc.remoteFinished}
            try require(rpc.guide("Change task. No tools. Reply only DSH_STEER_OK.",receipt:{_ in}),"steer submitted")
            _ = try await task.value
            try require(try rpc.result().contains("DSH_STEER_OK") && rpc.acceptedGuidance.count==1,"steer confirmed on same ACP session")
        }
        if all || flag=="desktop" {
            let ch=DesktopChannel(.dsh,folder:folder)
            ch.options=options
            let answer=try await ch.send("No tools. Reply only DSH_DESKTOP_OK.",observer:nil,progress:nil,allowed:{true})
            guard let record=ch.record else{throw WorkIssue.noAnswer}
            try require(answer.contains("DSH_DESKTOP_OK"),"native desktop creation")
            let history=try DSHHistory.lines(record)
            try require(history.count==2 && history.last?.text.contains("DSH_DESKTOP_OK")==true,"v4 public history only")
            var denied=false
            do {try await DSHHistory.validateResume(record,access:.full)}
            catch WorkIssue.dshPermission {denied=true}
            try require(denied,"mismatched native permissions refused")
            ch.options=WorkOptions(model:"unconfigured-test-provider/absent",effort:"",tier:"")
            let retry=try await ch.send("No tools. Reply only DSH_RESUME_OK.",observer:nil,progress:nil,allowed:{true})
            try require(retry.contains("DSH_RESUME_OK") && ch.record?.native==record.native,"desktop resume preserves ID")
            let catalog=try await DesktopCatalog.list(.dsh)
            try require(catalog.contains(where:{$0.native==record.native}),"session/list finds new desktop session")
            let session=WorkDesktopSession()
            session.configure(.dsh)
            session.folder=folder
            await session.reload()
            session.composeNew()
            session.models=try await DSHRuntime.pickerModels()
            guard let item=session.models.first(where:{$0.id==model}) else{throw WorkIssue.dshModel}
            session.chooseModel(item)
            session.draft="No tools. Reply only DSH_UI_OK."
            try require(session.canSend,"Desktop composer ready after provider selection")
            session.send()
            try await wait{!session.selected.isEmpty && !session.busy && !session.opening}
            let turn=session.turns[session.selected]?.last
            try require(turn?.reply?.contains("DSH_UI_OK")==true && turn?.state == .received && session.draft.isEmpty,
                        "Desktop composer and native dispatch delivered exactly one response")
        }
        let root=home.appendingPathComponent("fixture")
        let app=JarvisStore(dataFolder:root.appendingPathComponent("desktop"))
        app.firstDream=DreamSetup(stage:.deferred)
        app.homeAccess = .selected
        app.section = .work
        WorkHistory.shared.load(app.home)
        let work=WorkSession.shared
        work.memoryApp=app
        work.update(agent:.dsh,directory:folder)
        work.access = .restricted
        work.options=options
        work.changeMemory(.init(mode:.off))
        work.toolsEnabled=true
        if all || flag=="chat" {
            try require(work.submit("No tools. Reply only DSH_CHAT_OK.",english:true),"chat launch at default Workspace")
            try await wait{!work.active}
            try require(work.lines.last?.text.contains("DSH_CHAT_OK")==true && work.error==nil,
                        "Work chat with the team tool returns a model response")
        }
        if flag=="reject" {
            work.options = .standard(.dsh)
            try require(work.submit("No tools. Reply only DSH_TEST_OK.",english:true),"test an intentionally invalid default account")
            try await wait{!work.active}
            try require(work.error==ChatFailure.dshCredentials.message(true) && work.canRecoverDSH && !work.options.model.isEmpty,
                        "failed Work default identifies authentication and the actual provider")
            let tabs=WorkTabs.shared
            work.newDSHDraft(in:tabs)
            let child=tabs.current
            try require(child !== work && child.agent == .dsh && child.draft==work.lines.last?.text &&
                        !child.active && child.lines.isEmpty && !child.configurationLocked && child.memoryScope==work.memoryScope,
                        "Work recovery opens an unlocked new chat, retaining only the draft and permissions")
            let ch=DesktopChannel(.dsh,folder:folder)
            ch.options = .standard(.dsh)
            var rejected=false
            do {_=try await ch.send("No tools. Reply DSH_TEST_OK.",observer:nil,progress:nil,allowed:{true})}
            catch WorkIssue.dshCredentials {rejected=true}
            try require(rejected && ch.available,"Desktop propagates the same actionable authentication failure")
        }
        if all || flag=="timer" {
            guard let target=WorkTimerTarget(work) else{throw WorkIssue.failed}
            let now=Date()
            var job=WorkTimerTarget.draft("No tools. Output only DSH_TIMER_OK.",for:target,now:now)
            job.date=now.addingTimeInterval(-1)
            try require(app.planner.save(job),"schedule persisted")
            app.planner.tickWork(app,now:now)
            app.planner.tickWork(app,now:now)
            try await wait{!work.active}
            let result=app.planner.jobs.first{$0.id==job.id}
            if let e=work.error {print("Work failure",e.prefix(100))}
            try require(result?.result?.contains("DSH_TIMER_OK")==true && result?.enabled==false && work.lines.count==2,"one delivery despite duplicate tick")
        }
        if all || flag=="goal" {
            try require(work.startGoal("Use no tools. On the first request draft 100 numbered sentences. After the user resumes, output DSH_GOAL_OK [GOAL_DONE].",english:true),"goal launch")
            try await wait{work.currentGoal?.status=="active" || !work.active}
            guard let saved=work.currentGoal else{throw WorkIssue.noAnswer}
            try require(work.startGoal("pause",english:true),"goal pause submitted")
            try await wait{!work.active}
            try require(work.currentGoal?.status=="paused","goal paused")
            try require(work.startGoal("resume",english:true),"goal resume")
            try await wait{!work.active}
            try require(work.currentGoal?.threadId==saved.threadId && work.currentGoal?.status=="complete","same session goal completion")
            try require(work.startGoal("clear",english:true),"goal clear request")
            try await wait{!work.active}
            try require(work.currentGoal==nil,"goal cleared")
        }
        if all || flag=="cancel" {
            try require(work.submit("No tools. List 70 birds.",english:true),"chat accepted")
            try await wait{work.live?.canGuide==true || !work.active}
            let wasActive=work.active
            work.cancel()
            try require(wasActive && !work.active,"cancel stops running chat")
            try require(work.submit("Reply with only DSH_RETRY_OK. Use no tools.",english:true),"resubmit")
            try await wait{!work.active}
            try require(work.lines.last?.text.contains("DSH_RETRY_OK")==true,"subsequent reply")
        }
    }
}
