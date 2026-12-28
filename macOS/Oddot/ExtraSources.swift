import AppKit
import EventKit
import Foundation
import Security
import SwiftUI

struct ExtraSource:Identifiable,Sendable {
    let id:String
    let zh:String
    let en:String
    let scope:String
    let english:String
    static let native = [
        Self(id:"wecom",zh:"企业微信",en:"WeCom",scope:"待办、日程、会议、文档索引与机器人会话",english:"To-dos, calendar, meetings, document index and bot sessions"),
        Self(id:"apple-reminders",zh:"提醒事项",en:"Reminders",scope:"Apple · 所选列表",english:"Apple · Selected lists"),
        Self(id:"apple-notes",zh:"备忘录",en:"Notes",scope:"Apple · 所选文件夹",english:"Apple · Selected folders"),
        Self(id:"apple-weather",zh:"天气",en:"Weather",scope:"城市天气直连或快捷指令",english:"Direct city weather or Shortcuts")]
    static let downloads = [
        Self(id:"google-workspace",zh:"Google Workspace",en:"Google Workspace",scope:"云端硬盘、日历或 Gmail",english:"Drive, Calendar or Gmail"),
        Self(id:"ms-teams",zh:"Microsoft Teams",en:"Microsoft Teams",scope:"指定频道或聊天",english:"One channel or chat"),
        Self(id:"linear",zh:"Linear",en:"Linear",scope:"可访问的议题与进度",english:"Accessible issues and status"),
        Self(id:"slack",zh:"Slack",en:"Slack",scope:"指定频道的消息",english:"Selected channel history"),
        Self(id:"wechat-export",zh:"微信",en:"WeChat",scope:"本地桥接自动同步或明文导入",english:"Local bridge sync or plaintext import")]
    static let all=native+downloads
    static var ids:Set<String> {Set(all.map(\.id))}
    var thirdParty:Bool {Self.downloads.contains{$0.id==id}}
    var cloud:Bool {thirdParty && id != "wechat-export"}
    static func info(_ id:String)->Self? {all.first{$0.id==id}}
    func location(_ root:URL)->URL {root.appendingPathComponent(id,isDirectory:true)}
    func file(_ root:URL,_ name:String)->URL {location(root).appendingPathComponent(name)}
    struct Receipt:Codable {
        var scope:String
        var count:Int
        var date:Date
        var wechatScope: WeChatImportScope?
    }
    func receipt(_ root:URL)->Receipt? {
        let limit = id == "wechat-export" ? WeChatImportScope.maxBytes : 65536
        guard let bytes=try? LocalConnector.read(file(root,"receipt.json"),max:limit) else{return nil}
        return try? JSONDecoder().decode(Receipt.self,from:bytes)
    }
    func installed(_ root:URL)->Bool {
        if !thirdParty {return true}
        guard let data=try? LocalConnector.read(file(root,"definition.json"),max:262144) else{return false}
        if ExchangePackage.digest(data)==sourceDigests[id] {return true}
        if let sigBytes=try? LocalConnector.read(file(root,"definition.sig"),max:1024),
           let sig=String(data:sigBytes,encoding:.utf8) {
            // A local install belongs to its original schema even after the user switches catalogs.
            return ConnectorMarket.allCases.contains { ExchangePackage.trusted(data, for:self, signature:sig, market:$0) }
        }
        return false
    }
    // Only persist/read compact codes. Never put process output in the UI.
    func failureCode(_ root:URL) -> String? {
        guard let data=try? LocalConnector.read(file(root,"failure"),max:128),
              let code=String(data:data,encoding:.utf8)?.trimmingCharacters(in:.whitespacesAndNewlines),
              !code.isEmpty, code.utf8.allSatisfy({ (97...122).contains($0) || $0==95 || (48...57).contains($0) }) else {return nil}
        return code
    }
    func item(_ root:URL)->ConnectorInfo {
        let record=receipt(root)
        var item=ConnectorInfo(id,zh,en,scope,english)
        item.connected=record != nil && FileManager.default.fileExists(atPath:file(root,"snapshot.sqlite3").path)
        item.lastSync=record?.date
        item.issue=FileManager.default.fileExists(atPath:file(root,"failure").path)
        return item
    }
    // Only verified catalog definitions use guide/agent as the Chinese/English pair.
    // Local imports can contain arbitrary user-authored instructions in either field.
    static func catalogGuide(_ guide: String, agent: String, english: Bool) -> String {
        // Localize presentation only. The signed file, helper names and paths must remain intact.
        let previous = NSRegularExpression.escapedPattern(for: ProfileMigration.previousName)
        let text = (english ? agent : guide).replacingOccurrences(
            of: #"(?<![/\w-])\#(previous)(?![\w-])"#, with: "Oddot", options: .regularExpression)
        return OddotLanguage.guide(text, english: english)
    }
    func guide(_ root:URL, en:Bool)->String {
        if thirdParty,installed(root),let data=try? LocalConnector.read(file(root,"definition.json"),max:262144),
           let pkg=try? JSONDecoder().decode(LocalConnector.Package.self,from:data) {
            return Self.catalogGuide(pkg.guide, agent: pkg.agent, english: en)
        }
        guard let dir=Bundle.main.resourceURL else{return ""}
        let text = (try? String(contentsOf:dir.appendingPathComponent("SourceGuides/"+id+"/"+(en ? "en":"zh-Hans")+"-human.md"),encoding:.utf8)) ?? ""
        return OddotLanguage.guide(text, english: en)
    }
    func keychain(_ root:URL,_ value:String?=nil,remove:Bool=false)throws->String {
        #if ODDOT_SANDBOX
        throw Failure("keychain")
        #else
        let account=WorkLaunch.digest([root.standardizedFileURL.path,id])
        var q:[String:Any]=[kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"local.oddot.source",kSecAttrAccount as String:account]
        if remove {
            let rc=SecItemDelete(q as CFDictionary)
            guard rc==errSecSuccess || rc==errSecItemNotFound else {throw Failure("keychain")}
            return ""
        }
        if let value {
            let changes=[kSecValueData as String:Data(value.utf8)]
            var rc=SecItemUpdate(q as CFDictionary,changes as CFDictionary)
            if rc==errSecItemNotFound {rc=SecItemAdd(q.merging(changes){_,v in v} as CFDictionary,nil)}
            guard rc==errSecSuccess else{throw Failure("keychain")}
            return value
        }
        q[kSecReturnData as String]=true
        var data:CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary,&data)==errSecSuccess,let data=data as? Data else{throw Failure("auth")}
        return String(decoding:data,as:UTF8.self)
        #endif
    }
    struct Failure:Error {
        let code:String
        init(_ code:String){self.code=code}
    }
    // Never consume code, server URLs or process arguments from a downloaded package.
    static func execute(_ path:String,_ args:[String],input:Data?=nil,seconds:Double=90)throws->Data {
        let proc=Process(),out=Pipe(),stream=Pipe()
        proc.executableURL=URL(fileURLWithPath:path)
        proc.arguments=args
        proc.standardOutput=out
        proc.standardError=FileHandle.nullDevice
        proc.standardInput=input == nil ? FileHandle.nullDevice : stream.fileHandleForReading
        proc.environment=["PATH":"/usr/bin:/bin","HOME":NSHomeDirectory(),"LC_ALL":"en_US.UTF-8"]
        try proc.run()
        let timeout=DispatchWorkItem { if proc.isRunning {proc.terminate()} }
        DispatchQueue.global().asyncAfter(deadline:.now()+seconds,execute:timeout)
        defer { timeout.cancel() }
        if let input {
            DispatchQueue.global().async {
                try? stream.fileHandleForWriting.write(contentsOf:input)
                try? stream.fileHandleForWriting.close()
            }
        }
        let data=out.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard data.count<=64*1024*1024 else {throw Failure("size")}
        guard proc.terminationStatus==0 else {throw Failure("source_read")}
        return data
    }
    static let notesScript = """
    function run(argv) {
      const Notes=Application('Notes'), filter=argv[0], out=[];
      const list=Notes.notes();
      for (const n of list) {
        if (n.passwordProtected()) continue;
        if (filter && n.container().name() !== filter) continue;
        out.push({id:n.id(),time:n.modificationDate().toISOString(),title:n.name(),body:n.plaintext().slice(0,12000)});
      }
      return JSON.stringify(out);
    }
    """
    static func reminders(_ selection:String,interactive:Bool) async throws->[[String:Any]] {
        let db=EKEventStore()
        if EKEventStore.authorizationStatus(for:.reminder) != .fullAccess {
            guard interactive,try await db.requestFullAccessToReminders() else{throw Failure("permission")}
        }
        let calendars=db.calendars(for:.reminder).filter{selection.isEmpty || $0.title==selection}
        guard !calendars.isEmpty else {throw Failure("scope")}
        let predicate=db.predicateForReminders(in:calendars)
        return try await withCheckedThrowingContinuation { result in
            db.fetchReminders(matching:predicate){ [db] items in
                _=db
                guard let items else {
                    let denied=EKEventStore.authorizationStatus(for:.reminder) != .fullAccess
                    result.resume(throwing:Failure(denied ? "permission":"reminders_read"))
                    return
                }
                let rows:[[String:Any]]=items.map { task in
                    let due=task.dueDateComponents.flatMap{Calendar.current.date(from:$0)}?.formatted() ?? ""
                    return ["id":task.calendarItemIdentifier,"time":(task.lastModifiedDate ?? task.creationDate ?? Date()).timeIntervalSince1970,
                            "title":task.title ?? "", "body":[task.isCompleted ? "✓":"○",task.calendar.title,due,task.notes ?? ""].joined(separator:" ")]
                }
                result.resume(returning:rows)
            }
        }
    }
    func authorizeOAuth(clientID:String,clientSecret:String,clientJSON:String,scope:String,tenant:String="organizations") async throws->String {
        guard ["google-workspace","ms-teams"].contains(id),let resources=Bundle.main.resourceURL else{throw Failure("source")}
        let request:[String:Any]=[
            "action":"oauth","kind":id,"client_id":clientID,"client_secret":clientSecret,
            "client_json":clientJSON,"scope":scope,"tenant":tenant
        ]
        let input=try JSONSerialization.data(withJSONObject:request)
        let data=try Self.execute(ConnectorRuntime.resources.appendingPathComponent("python/bin/python3.12").path,
            ["-I","-S","-B",resources.appendingPathComponent("OddotID/connector_sources.py").path],
            input:input,seconds:300)
        guard let response=try JSONSerialization.jsonObject(with:data) as? [String:Any],
              let secret=response["secret"] as? String,!secret.isEmpty else {
            throw Failure((try? JSONSerialization.jsonObject(with:data) as? [String:Any])?["error"] as? String ?? "auth")
        }
        return secret
    }
    static func wechatConversations(path: String) throws -> [WeChatConversation] {
        guard let resources = Bundle.main.resourceURL else { throw Failure("source") }
        let input = ["kind": "wechat-export", "scope": path, "action": "list_chats"]
        let data = try execute(ConnectorRuntime.resources.appendingPathComponent("python/bin/python3.12").path,
            ["-I", "-S", "-B", resources.appendingPathComponent("OddotID/connector_sources.py").path],
            input: try JSONEncoder().encode(input), seconds: 60)
        struct ListResult: Decodable { let chats: [WeChatConversation] }
        return try JSONDecoder().decode(ListResult.self, from: data).chats
    }

    func sync(_ root:URL, scope:String, secret:String, interactive:Bool,
              wechatScope: WeChatImportScope? = nil) async throws {
        guard installed(root),let resources=Bundle.main.resourceURL else {throw Failure("source")}
        let dir=location(root)
        let fm=FileManager.default
        try fm.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        guard try dir.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink != true else {throw Failure("destination")}
        // A failed import never replaces a last-known-good snapshot.
        let staging=dir.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:staging,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer {try? fm.removeItem(at:staging)}
        var request:[String:Any]=["kind":id,"root":staging.path,"scope":scope]
        if cloud {request["secret"]=try secret.isEmpty ? keychain(root) : secret}
        if id=="apple-reminders" {request["rows"]=try await Self.reminders(scope,interactive:interactive)}
        if id=="apple-notes" {
            let data=try Self.execute("/usr/bin/osascript",["-l","JavaScript","-e",Self.notesScript,scope])
            guard let rows=try JSONSerialization.jsonObject(with:data) as? [[String:Any]], scope.isEmpty || !rows.isEmpty else {throw Failure("scope")}
            request["rows"]=rows
        }
        if id=="apple-weather" {
            let trimmed=scope.trimmingCharacters(in:.whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.lowercased()=="shortcut" || trimmed.lowercased().hasPrefix("shortcut:") {
                let output=staging.appendingPathComponent("forecast.txt")
                _=try Self.execute("/usr/bin/shortcuts",["run","Oddot Weather","--output-path",output.path],seconds:35)
                let text=String(decoding:try LocalConnector.read(output,max:100000),as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)
                guard !text.isEmpty else{throw Failure("empty")}
                let now=Date()
                request["rows"]=[["id":"forecast","time":now.timeIntervalSince1970,"title":"Apple Weather","body":text] as [String:Any]]
            }
        }
        if OddotHookRegistry.shared.hasHandlers(.connectorBeforeStore) {
            let body = try JSONSerialization.data(withJSONObject: request)
            let hooked = try await OddotHookRegistry.shared.run(
                point: .connectorBeforeStore,
                payload: OddotHookPayload(source: id, scope: scope, metadata: ["kind": id], body: body))
            if let replaced = try? JSONSerialization.jsonObject(with: hooked.body) as? [String: Any] {
                request = replaced
            }
        }
        // Enforce the chosen scope after hooks. Timed refreshes reuse the
        // last successful selection, including a deliberately empty allowlist.
        var applied: WeChatImportScope?
        if id == "wechat-export" {
            let last = receipt(root)
            guard request["kind"] as? String == id, request["root"] as? String == staging.path,
                  request["scope"] as? String == scope, request["action"] == nil else { throw Failure("wechat_scope") }
            if wechatScope == nil && last == nil && fm.fileExists(atPath: file(root, "receipt.json").path) {
                throw Failure("wechat_scope")
            }
            let rules = wechatScope ?? last?.wechatScope ?? WeChatImportScope()
            applied = rules
            request["wechatScope"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(rules))
        }
        let data=try Self.execute(ConnectorRuntime.resources.appendingPathComponent("python/bin/python3.12").path,
            ["-I","-S","-B",resources.appendingPathComponent("OddotID/connector_sources.py").path],
            input:try JSONSerialization.data(withJSONObject:request),seconds:180)
        guard let response=try JSONSerialization.jsonObject(with:data) as? [String:Any],let count=response["count"] as? Int else {
            throw Failure((try? JSONSerialization.jsonObject(with:data) as? [String:Any])?["error"] as? String ?? "format")
        }
        if cloud,let credential=response["updated"] as? String ?? (secret.isEmpty ? nil:secret) {_=try keychain(root,credential)}
        try Task.checkCancellation()
        let source=staging.appendingPathComponent(id+"/snapshot.sqlite3")
        let receiptData = try JSONEncoder().encode(Receipt(scope:scope,count:count,date:Date(),wechatScope:applied))
        let destination = file(root,"snapshot.sqlite3")
        let previous = staging.appendingPathComponent("previous.sqlite3")
        if applied != nil {
            guard receiptData.count <= WeChatImportScope.maxBytes else { throw Failure("size") }
            if fm.fileExists(atPath: destination.path) { try fm.linkItem(at: destination, to: previous) }
        }
        guard rename(source.path,destination.path)==0 else{throw Failure("save")}
        do {
            try receiptData.write(to:file(root,"receipt.json"),options:.atomic)
        } catch {
            if applied != nil {
                if fm.fileExists(atPath: previous.path) { _ = rename(previous.path, destination.path) }
                else { try? fm.removeItem(at: destination) }
            }
            throw Failure("save")
        }
        try? fm.removeItem(at:file(root,"failure"))
        await OddotHookRegistry.shared.emit(
            point: .connectorAfterSync,
            payload: OddotHookPayload(source: id, scope: scope, metadata: ["count": String(count)]))
    }
}
@MainActor final class SourceRefresh:ObservableObject {
    static let shared=SourceRefresh()
    @Published private(set) var active=Set<String>()
    @Published var errors=[String:String]()
    func authorizeWeCom(root:URL,display:@escaping (NSImage)->Void) async throws {
        guard active.insert("wecom").inserted else {throw ExtraSource.Failure("wecom_busy")}
        defer {active.remove("wecom")}
        try await WeComConnection.authorize(root:root,display:display)
        errors["wecom"]=nil
    }
    @discardableResult func refresh(_ source:ExtraSource,root:URL,selection:String?=nil,secret:String="",
                                    wechatScope: WeChatImportScope? = nil) async ->Bool {
        let id=source.id
        guard active.insert(id).inserted else{return false}
        defer {active.remove(id)}
        guard let scope=selection ?? source.receipt(root)?.scope else{return false}
        do {
            try await Task.detached(priority:.utility){
                try await source.sync(root,scope:scope,secret:secret,interactive:selection != nil,wechatScope:wechatScope)
            }.value
            errors[id]=nil
            return true
        } catch {
            let code=(error as? ExtraSource.Failure)?.code ?? "sync"
            errors[id]=code
            try? Data(code.utf8).write(to:source.file(root,"failure"),options:.atomic)
            return false
        }
    }
}
