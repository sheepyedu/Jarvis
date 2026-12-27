import Foundation

/// Leave credential handling and routing to DSH. Public ACP metadata drives
/// model selection. A Desktop preference is only a hint in the picker.
enum DSHRuntime {
    typealias Object = [String: Any]
    /// ACP often reports -32603 plus a generic message. Classify its nested
    /// details in memory and retain only a category. Never log provider text,
    /// paths, request URLs or authentication material.
    static func failure(_ error: Object, request: Int) -> WorkIssue {
        var remaining = 12_288
        var summary = ""
        func collect(_ value: Any?, depth: Int) {
            guard remaining > 0, depth < 5 else { return }
            if let object = value as? Object {
                for key in ["code", "status", "statusCode", "type", "message", "details", "detail", "error", "cause", "data"] {
                    collect(object[key], depth: depth + 1)
                }
            } else if let list = value as? [Any] {
                for item in list.prefix(5) { collect(item, depth: depth + 1) }
            } else if let value = (value as? String) ?? (value as? NSNumber)?.stringValue {
                let text = value.prefix(remaining)
                summary += " " + text
                remaining -= text.count
            }
        }
        collect(error, depth: 0)
        let text = summary.lowercased().replacingOccurrences(of: "_", with: " ")
        func has(_ samples: [String]) -> Bool { samples.contains(where: text.contains) }
        if request == 2 && has(["cannot resolve", "no such file", "not a directory", "invalid cwd",
                               "eacces", "eperm", "permission denied", "workspace root"]) { return .dshWorkspace }
        if has(["authentication", "unauthorized", "api key", "sign in", "login required", "invalid token",
                "token expired", "invalid credentials", "认证失败", "密钥无效", "未登录"])
            || text.range(of: #"\b401\b"#, options: .regularExpression) != nil { return .dshCredentials }
        if has(["quota", "rate limit", "insufficient balance", "余额不足", "限流"])
            || text.range(of: #"\b(402|429)\b"#, options: .regularExpression) != nil { return .dshQuota }
        if has(["econnrefused", "econnreset", "enotfound", "etimedout", "fetch failed", "network error",
                "connection refused", "connection failed", "gateway timeout", "connection error", "连接失败"]) { return .dshConnection }
        if request == 4 || request == 5 || has(["model not found", "no such model", "unknown model",
               "model is not available", "provider not found", "invalid model", "模型不存在"]) { return .dshModel }
        if has(["permission denied", "forbidden", "access denied"]) { return .authorization }
        return .failed
    }
    static func executable(home: URL) -> String? {
        for applications in [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")] {
            let bundle = applications.appendingPathComponent("DeepSeek Harness.app")
            let path = bundle.appendingPathComponent("Contents/Resources/runtime/cli/bin/dsh").path
            if WorkBridge.executable(path), Bundle(url: bundle)?.bundleIdentifier == "com.deepseek.dsh" { return path }
        }
        return nil
    }

    static var home: URL {
        if let text = ProcessInfo.processInfo.environment["DSH_HOME"], text.hasPrefix("/") {
            return URL(fileURLWithPath: text, isDirectory: true)
        }
        return WorkBridge.home.appendingPathComponent(".dsh",isDirectory:true)
    }

    static func terminal(_ binary:String,_ access:WorkAccess,_ options:WorkOptions) throws -> [String] {
        let python=ConnectorRuntime.resources.appendingPathComponent("python/bin/python3.12").path
        guard let script=Bundle.main.resourceURL?.appendingPathComponent("JarvisDSH/terminal.py"),
              FileManager.default.fileExists(atPath:script.path), FileManager.default.isExecutableFile(atPath:python)
        else {throw WorkIssue.notInstalled}
        return [python,"-I","-B",script.path,binary,"--permission",permission(access),
                "--model",options.model,"--effort",options.effort]
    }
    static func permission(_ access: WorkAccess) -> String {
        switch access {
        case .restricted: return "read-only"
        case .workspace: return "workspace-write"
        case .full: return "danger-full-access"
        }
    }
    static func arguments(input: [String], driver: WorkRPC?) throws -> ([String], URL?) {
        guard input == ["acp"], let driver else { return (input, nil) }
        // DSH persists even a new, empty session. Isolate chat and catalog work
        // from the user's real desktop while leaving the provider profile intact.
        #if JARVIS_SANDBOX
        let dir = SandboxRuntime.scratchDirectory.appendingPathComponent("Jarvis-DSH-" + UUID().uuidString)
        #else
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Jarvis-DSH-" + UUID().uuidString)
        #endif
        try FileManager.default.createDirectory(at:dir, withIntermediateDirectories:false, attributes:[.posixPermissions:0o700])
        do {
            let patch = dir.appendingPathComponent("scope.yml")
            let encoder=JSONEncoder()
            encoder.outputFormatting = .withoutEscapingSlashes
            let path = String(decoding: try encoder.encode(dir.appendingPathComponent("sessions").path), as: UTF8.self)
            var rules = """
            - id: sandbox-policy
              config:
                mode: \(permission(driver.access))
                workspaceRoot: !!js process.cwd()
            - id: approval
              config:
                policy: \(driver.access == .full ? "never" : "ask")

            """
            if driver.dshNoLocalTools {
                // Home selected/memory access is narrower than read-only Work.
                // Explicitly remove the local tool front-ends from this ACP turn.
                for id in ["tool-bash","tool-pwsh","tool-jobs","tool-fs","tool-fs-search",
                           "tool-web","tool-subagent","tool-subagent-control","tool-subagent-fork",
                           "tool-agent-team","tool-workflow","tool-skill","tool-plugin-manager",
                           "agent-instructions","skill-filesystem","upstream-skills"] {
                    rules += "- id: "+id+"\n  disabled: true\n"
                }
            }
            if driver.desktopMode == nil && driver.goalRequest == nil {
                rules += "- id: session-persistence-jsonl\n  config:\n    root: " + path + "\n"
            }
            try rules.write(to:patch,atomically:true,encoding:.utf8)
            return (input + ["--patch", patch.path], dir)
        } catch {
            try? FileManager.default.removeItem(at:dir)
            throw error
        }
    }
    static func validSession(_ id:String) -> Bool {
        if UUID(uuidString:id) != nil { return true }
        return id.hasPrefix("session-") && UUID(uuidString:String(id.dropFirst(8))) != nil
    }
    static func unpack(_ value: String) -> [String]? {
        guard value.utf8.count <= 1024, let pair = try? JSONDecoder().decode([String].self,from:Data(value.utf8)),
              pair.count == 2, !pair[0].contains("/"), pair.allSatisfy(WorkOptions.valid),
              WorkOptions.valid(pair.joined(separator:"/")) else {return nil}
        return pair
    }
    static func modelValue(_ model:String, in configs:[Object]) -> String? {
        guard let row = configs.first(where:{$0["category"] as? String == "model" || $0["id"] as? String == "model"}) else {return nil}
        let options = groups(row)
        let values = options.compactMap { item -> (String,[String])? in
            guard let id=item.option["value"] as? String,let pair=unpack(id) else{return nil}
            return (id,pair)
        }
        if let exact = values.first(where:{$0.1.joined(separator:"/")==model}) {return exact.0}
        guard !model.contains("/") else{return nil}
        let matches=values.filter{$0.1[1] == model}
        return matches.count == 1 ? matches.first?.0 : nil
    }
    private static func groups(_ row:Object) -> [(label:String,option:Object)] {
        var result=[(String,Object)]()
        for item in row["options"] as? [Object] ?? [] {
            if let options=item["options"] as? [Object] {
                let label=String((item["name"] as? String ?? "").prefix(56))
                for option in options {result.append((label,option))}
            } else {result.append(("",item))}
        }
        return result
    }
    static func efforts(_ configs:[Object]) -> [String] {
        let row = configs.first { ($0["id"] as? String) == "reasoning_effort" }
        return (row?["options"] as? [Object] ?? []).compactMap{$0["value"] as? String}.filter(WorkOptions.valid)
    }
    static func models(_ configs:[Object], images:Bool) -> [WorkModel] {
        guard let row = configs.first(where:{$0["id"] as? String == "model"}) else {return []}
        let current = row["currentValue"] as? String
        let levels=efforts(configs)
        var seen=Set<String>()
        var selected=WorkModel(id:"",name:"DSH",efforts:levels,images:images)
        var rows=[WorkModel]()
        for (label, option) in groups(row) {
            guard let wire=option["value"] as? String,let pair=unpack(wire) else{continue}
            let id=pair.joined(separator:"/")
            guard seen.insert(id).inserted else {continue}
            let name=String((option["name"] as? String ?? pair[1]).prefix(120))
            let caption = (label.isEmpty ? pair[0] : label) + " · " + name
            rows.append(.init(id:id,name:caption,efforts:wire == current ? levels : [],images:images))
            if wire==current {selected = .init(id:"",name:caption,efforts:levels,images:images,detail:id)}
        }
        return [selected] + rows
    }
    /// The ACP route describes the billing channel, not a successful login.
    /// Never infer a paid plan, remaining quota or validity from a file on disk.
    static func channel(for model:String, name:String?, english:Bool) -> String? {
        let first = name?.components(separatedBy:" · ").first
        let provider = model.split(separator:"/",maxSplits:1).first.map(String.init) ?? ""
        if provider=="deepseek-account" || (provider.isEmpty && first=="DeepSeek Account") {
            return english ? "DeepSeek account · Subscription" : "DeepSeek 官方账号 · 订阅"
        }
        if provider=="deepseek-official" || (provider.isEmpty && first=="DeepSeek API") { return "DeepSeek API" }
        if !provider.isEmpty {return (first == model ? provider : first ?? provider) + " · API"}
        if let first, first != "DSH" {return first}
        return nil
    }
    static func account() async -> WorkAccount {
        guard let defaults=try? await catalog().first else {return WorkAccount()}
        return account(for:defaults)
    }
    static func account(for model:WorkModel) -> WorkAccount {
        let source=String(model.name.components(separatedBy:" · ").first ?? "DSH")
        let api=source.lowercased().contains("api")
        return WorkAccount(signedIn:nil,plan:source,apiLogin:api)
    }
    static func catalog() async throws -> [WorkModel] {
        let rpc=WorkRPC(agent:.dsh, options:.standard(.dsh))
        _ = try await WorkBridge.invoke("dsh",["acp"],timeout:20,driver:rpc)
        guard !rpc.models.isEmpty else {
            // A graceful ACP shutdown can still follow a rejected session/new.
            _ = try rpc.result()
            throw WorkIssue.noAnswer
        }
        return rpc.models
    }
    /// Read only the two literal public identifiers in DSH's standard desktop
    /// override. Do not evaluate YAML tags, inspect the credential store or
    /// execute the desktop profile. Unrecognized layouts have no preference.
    static func desktopHint(at home:URL) -> String? {
        let file=home.appendingPathComponent("profiles/desktop/cordis.patch.yml")
        guard WorkChildIsolation.canonical(file) == WorkChildIsolation.canonical(home)+"/profiles/desktop/cordis.patch.yml",
              let meta=try? file.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey]),
              meta.isRegularFile==true, let size=meta.fileSize, size<2_000_000,
              let stream=fopen(file.path,"r") else{return nil}
        defer {fclose(stream)}
        var buffer=[CChar](repeating:0,count:4096)
        var inside=false, config=false
        var ids=[String:String]()
        while fgets(&buffer,Int32(buffer.count),stream) != nil {
            let row=String(cString:buffer).trimmingCharacters(in:.newlines)
            if row.hasPrefix("- ") {
                if inside {break}
                inside = row=="- id: agent-default-model"
                continue
            }
            guard inside, !row.isEmpty, !row.trimmingCharacters(in:.whitespaces).hasPrefix("#") else{continue}
            if row=="  config:" {config=true; continue}
            guard config, row.hasPrefix("    provider: ") || row.hasPrefix("    model: ") else{return nil}
            let pair=row.dropFirst(4).split(separator:":",maxSplits:1)
            guard pair.count==2 else{return nil}
            let name=String(pair[0]), id=String(pair[1].dropFirst())
            guard ids[name]==nil, WorkOptions.valid(id) else{return nil}
            ids[name]=id
        }
        guard let provider=ids["provider"],!provider.contains("/"),let model=ids["model"],
              WorkOptions.valid(provider+"/"+model) else{return nil}
        return provider+"/"+model
    }
    static func pickerModels() async throws -> [WorkModel] {
        var models=try await catalog()
        guard let hint=desktopHint(at:home),let index=models.firstIndex(where:{$0.id==hint}) else{return models}
        var row=models.remove(at:index)
        row.dshDesktopChoice=true
        models.insert(row,at:1)
        return models
    }
    static func explicitID(_ model:WorkModel) -> String {
        if model.id.isEmpty, model.detail.contains("/"), WorkOptions.valid(model.detail) {return model.detail}
        return model.id
    }
    /// If several providers can receive the request, require an explicit first
    /// selection. A single-provider profile may keep its own native default.
    static func needsSelection(_ models:[WorkModel]) -> Bool {
        let routes=Set(models.compactMap{$0.id.split(separator:"/",maxSplits:1).first.map(String.init)})
        return routes.count != 1 || models.first(where:{$0.id.isEmpty})?.detail.isEmpty != false
    }
}

#if JARVIS_ZSTD
@_silgen_name("ZSTD_findFrameCompressedSize") private func dshFrame(_ p:UnsafeRawPointer?,_ count:Int)->Int
@_silgen_name("ZSTD_decompressBound") private func dshBound(_ p:UnsafeRawPointer?,_ count:Int)->UInt64
@_silgen_name("ZSTD_decompress") private func dshUnpack(_ dst:UnsafeMutableRawPointer?,_ max:Int,_ src:UnsafeRawPointer?,_ count:Int)->Int
#endif

/// DSH advertises list + resume without loadSession. Read the local public
/// messages only on selection. Never replay history as a replacement prompt.
enum DSHHistory {
    typealias Obj = WorkBridge.Dict
    private static let cap=64*1024*1024
    static func files(at home:URL=DSHRuntime.home) throws -> [String:URL] {
        let fm=FileManager.default
        let sessions=home.appendingPathComponent("sessions").resolvingSymlinksInPath()
        var result=[String:URL]()
        guard fm.fileExists(atPath:sessions.path) else{return result}
        // Foundation may return /private/var entries when enumerating /var.
        // Reject symlinks by file type at each boundary, not by URL spelling.
        let keys:[URLResourceKey]=[.isSymbolicLinkKey,.isDirectoryKey]
        func directory(_ item:URL) -> Bool {
            guard let info=try? item.resourceValues(forKeys:Set(keys)) else{return false}
            return info.isSymbolicLink==false && info.isDirectory==true
        }
        for project in try fm.contentsOfDirectory(at:sessions,includingPropertiesForKeys:keys,options:.skipsHiddenFiles) {
            try Task.checkCancellation()
            guard directory(project) else{continue}
            for session in (try? fm.contentsOfDirectory(at:project,includingPropertiesForKeys:keys,options:.skipsHiddenFiles)) ?? [] {
                let id=session.lastPathComponent
                guard DSHRuntime.validSession(id), directory(session) else{continue}
                for name in ["session.v4.jsonl.zstd","session.v4.jsonl","session.jsonl"] {
                    let file=session.appendingPathComponent(name)
                    if let meta=try? file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey]),
                       meta.isRegularFile==true,meta.isSymbolicLink==false {
                        result[id]=file;break
                    }
                }
            }
        }
        return result
    }
    private static func bytes(_ file:URL) throws -> Data {
        guard let meta=try? file.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey]),
              meta.isRegularFile==true,let length=meta.fileSize,length<=cap else{throw WorkIssue.tooLarge}
        let data=try Data(contentsOf:file)
        guard file.pathExtension=="zstd" else{return data}
        #if JARVIS_ZSTD
        var decoded=Data()
        try data.withUnsafeBytes { (raw:UnsafeRawBufferPointer) in
            guard let base=raw.baseAddress else{throw WorkIssue.failed}
            var offset=0
            while offset < raw.count {
                try Task.checkCancellation()
                let source=base.advanced(by:offset)
                let length=dshFrame(source,raw.count-offset)
                guard length>0,length<=raw.count-offset else{throw WorkIssue.failed}
                let bound=dshBound(source,length)
                guard bound<=UInt64(cap) else{throw WorkIssue.tooLarge}
                var output=Data(count:Int(bound))
                let count=output.withUnsafeMutableBytes{dshUnpack($0.baseAddress,Int(bound),source,length)}
                guard count>=0,count<=Int(bound),decoded.count<=cap-count else{throw WorkIssue.failed}
                decoded.append(output.prefix(count))
                offset+=length
            }
        }
        return decoded
        #else
        throw WorkIssue.failed
        #endif
    }
    static func read(_ row:DesktopRecord) throws -> (lines:[WorkLine],mode:String?,model:String?) {
        guard row.provider == .dsh, let file=try files()[row.native] else{throw WorkIssue.failed}
        let content=try bytes(file)
        var lines=[WorkLine](), mode:String?, model:String?
        var matched=false
        for packet in content.split(separator:10) {
            try Task.checkCancellation()
            guard let event=WorkBridge.dict(Data(packet)),let type=event["type"] as? String else {throw WorkIssue.failed}
            if type=="session" {
                guard let folder=event["cwd"] as? String, folder.hasPrefix("/"),
                      WorkChildIsolation.canonical(URL(fileURLWithPath:folder)) == WorkChildIsolation.canonical(row.folder),
                      event["id"] as? String==row.native else{throw WorkIssue.authorization}
                matched=true; continue
            }
            guard let data=event["data"] as? Obj else{continue}
            if type=="sandbox/mode" {mode=data["mode"] as? String}
            if type=="model/selection" || (type=="request/context" && model==nil),
               let provider=data["provider"] as? String,let name=data["model"] as? String,
               !provider.contains("/"), WorkOptions.valid(provider), WorkOptions.valid(name) {
                model=provider+"/"+name
            }
            let mine = type=="user/message"
            guard mine || type=="assistant/message",let message = mine ? data : data["message"] as? Obj else{continue}
            let source=(message["source"] as? Obj)?["kind"] as? String
            if mine && source != "user" {continue}
            let text=(message["content"] as? [Obj] ?? []).filter{$0["type"] as? String=="text"}.compactMap{$0["text"] as? String}.joined(separator:"\n")
            if !text.isEmpty {lines.append(.init(sentAt:DesktopCatalog.date(event["time"]),mine:mine,text:DesktopCatalog.clean(text)))}
        }
        guard matched else {throw WorkIssue.authorization}
        return (lines,mode,model)
    }
    static func lines(_ row:DesktopRecord) throws -> [WorkLine] {try read(row).lines}
    @discardableResult static func validateResume(_ row:DesktopRecord,access:WorkAccess) async throws -> String? {
        let value=try await Task.detached(priority:.userInitiated){try read(row)}.value
        // DSH restores the session's own policy. Do not label a previously
        // writable session as read-only just because an environment flag changed.
        guard value.mode==DSHRuntime.permission(access) else {throw WorkIssue.dshPermission}
        return value.model
    }
}
