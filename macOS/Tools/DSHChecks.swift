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
            let profile=home.appendingPathComponent("profiles/desktop")
            try fm.createDirectory(at:profile,withIntermediateDirectories:true)
            let patch=profile.appendingPathComponent("cordis.patch.yml")
            let prefix="- id: agent-default-model\n  config:\n    provider: demo\n    model: "
            try (prefix+"sample\n- id: irrelevant").write(to:patch,atomically:true,encoding:.utf8)
            try require(DSHRuntime.desktopHint(at:home)=="demo/sample","only an explicit desktop provider pair is suggested")
            try (prefix+"!!js process.env.UNSAFE").write(to:patch,atomically:true,encoding:.utf8)
            try require(DSHRuntime.desktopHint(at:home)==nil,"ignore expressions in profile hints")
            let automatic=WorkModel(id:"",name:"ACP default",detail:"p1/a")
            let suite="jarvis.dsh.composer."+UUID().uuidString
            let defaults=UserDefaults(suiteName:suite)!
            defer { defaults.removePersistentDomain(forName:suite) }
            let chat=HomeComposer(defaults:defaults)
            chat.agent = .dsh
            chat.folder = folder
            chat.choose(WorkModel(id:"p1/a",name:"A"))
            try require(chat.options.model=="p1/a" && !chat.configurationLocked,
                        "picking an explicit DSH route sets options before first send")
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
            var finished = false
            let task=Task {
                defer { finished = true }
                return try await WorkBridge.invoke("dsh",["acp"],at:folder,timeout:65,driver:rpc)
            }
            try await wait {rpc.canGuide || finished}
            try require(rpc.guide("Change task. No tools. Reply only DSH_STEER_OK.",receipt:{_ in}),"steer submitted")
            _ = try await task.value
            try require(try rpc.result().contains("DSH_STEER_OK") && rpc.acceptedGuidance.count==1,"steer confirmed on same ACP session")
        }
    }
}
