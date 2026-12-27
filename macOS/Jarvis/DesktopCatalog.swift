import Foundation
import AppKit

/// Read-only history queries and persistent sends use the same protocol as
/// the desktop client. Never replay a transcript as an attempted "resume".
enum DesktopProtocolMode {
    case list(cursor: String?)
    case turns(String, cursor:String? = nil)
    case replay(String, URL)
    case chat(String?)
    var native: String? {
        switch self { case .chat(let id): id; case .turns(let id,_), .replay(let id,_): id; default: nil }
    }
    var query: (method: String,params:WorkBridge.Dict)? {
        switch self {
        case .list(let cursor):
            var args:WorkBridge.Dict=["currentAccountOnly":true,"archived":false,
                "sourceKinds":["vscode","appServer"],"sortKey":"updated_at","limit":100]
            if let cursor { args["cursor"]=cursor }
            return ("thread/list",args)
        case .turns(let id,let cursor):
            var args:WorkBridge.Dict=["threadId":id,"itemsView":"full","sortDirection":"desc","limit":32]
            if let cursor {args["cursor"]=cursor}
            return ("thread/turns/list",args)
        case .replay(let id, let directory):
            return ("session/load",["sessionId":id,"cwd":directory.path,"mcpServers":[]])
        case .chat: return nil
        }
    }
    func agentQuery(_ agent:WorkAgent)->(method:String,params:WorkBridge.Dict)? {
        if agent.usesACP, case .list(let cursor)=self {
            return ("session/list", cursor.map{["cursor":$0]} ?? [:])
        }
        return query
    }
}

struct DesktopRecord: Sendable {
    let provider:WorkAgent
    let native:String
    let title:String
    let folder:URL
    let updated:Date
    var claudeID:String?
    var managedID:String {
        "jarvis_session_id:"+String(WorkLaunch.digest(["desktop",provider.rawValue,native]).prefix(32))
    }
}

enum DesktopCatalog {
    typealias Obj=WorkBridge.Dict
    static func arguments(_ agent:WorkAgent, _ access:WorkAccess)->[String] {
        switch agent {
        case .codex: return WorkRPC.arguments
        case .antigravity:
            // agy normally uses an unrelated antigravity-cli profile.
            return ["acp","--stdio","--disable-telemetry","--app-data-dir","antigravity",
                    access == .full ? "--dangerously-skip-permissions":"--sandbox"]
        case .dsh: return ["acp"]
        case .claude: return []
        }
    }
    static func query(_ agent:WorkAgent,mode:DesktopProtocolMode) async throws -> Obj {
        guard agent != .claude else {throw WorkIssue.authorization}
        let driver=WorkRPC(agent:agent)
        driver.desktopMode=mode
        driver.teamEnabled=false
        _ = try await WorkBridge.invoke(agent.command, arguments(agent,.restricted),timeout:28, driver:driver)
        try Task.checkCancellation()
        guard let data=driver.desktopResult else {throw WorkIssue.noAnswer}
        return data
    }
    static func date(_ value:Any?) -> Date? {
        if let n=value as? NSNumber,n.doubleValue>0 {
            return Date(timeIntervalSince1970:n.doubleValue/(n.doubleValue>100000000000 ? 1000:1))
        }
        guard let s=value as? String else{return nil}
        let parser=ISO8601DateFormatter()
        if let d=parser.date(from:s) {return d}
        parser.formatOptions=[.withInternetDateTime,.withFractionalSeconds]
        return parser.date(from:s)
    }
    static func name(_ raw:String, fallback:String)->String {
        let value=String(raw.prefix(400)).components(separatedBy:"[Jarvis JVR-")[0]
            .split(whereSeparator:\.isWhitespace).joined(separator:" ")
        return value.isEmpty ? fallback : String(value.prefix(100))
    }
    static func clean(_ raw:String)->String {
        var text=raw.trimmingCharacters(in:.whitespacesAndNewlines)
        if let tail=text.range(of:#"\s*\[Jarvis (JVR-[0-9A-Fa-f-]{36})\] End the final reply with a separate line containing exactly \1\.\s*$"#,options:.regularExpression) {
            text.removeSubrange(tail)
        }
        if let tail=text.range(of:#"(^|\n)JVR-[0-9A-Fa-f-]{36}\s*$"#,options:.regularExpression) {text.removeSubrange(tail)}
        return text.trimmingCharacters(in:.whitespacesAndNewlines)
    }
    static func list(_ agent:WorkAgent) async throws -> [DesktopRecord] {
        if agent == .claude { return await Task.detached(priority:.utility){claudeRecords()}.value }
        // ACP lists archived cards as well. The desktop app marks the header
        // (chunk -1), not the message chunks belonging to that conversation.
        let archived:Set<String>
        if agent == .antigravity {
            let path=WorkBridge.home.appendingPathComponent(".gemini/antigravity/conversation_summaries.db")
            archived=Set(ConnectorBridge.rows(path,
                "SELECT conversation_id FROM conversations_fts WHERE chunk_index=-1 AND archived=1").compactMap(\.first))
        } else {archived=[]}
        let dshFiles: [String:URL] = agent == .dsh ? (try await Task.detached(priority:.utility){try DSHHistory.files()}.value) : [:]
        var cursor:String?,seen=Set<String>(),ids=Set<String>(),rows=[DesktopRecord]()
        while true {
            try Task.checkCancellation()
            let data=try await query(agent,mode:.list(cursor:cursor))
            let codex=agent == .codex
            guard let list=data[codex ? "data":"sessions"] as? [Obj] else{throw WorkIssue.failed}
            for item in list {
                guard let id=item[codex ? "id":"sessionId"] as? String,(agent == .dsh ? DSHRuntime.validSession(id) : UUID(uuidString:id) != nil),
                      !archived.contains(id),ids.insert(id).inserted else{continue}
                if codex {
                    guard item["ephemeral"] as? Bool != true, item["canAcceptDirectInput"] as? Bool != false,
                          !(item["parentThreadId"] is String), !(item["attachedToThreadId"] is String),
                          ["vscode","appServer"].contains(item["source"] as? String ?? ""),
                          item["modelProvider"] as? String == "openai" else {continue}
                    let origin=item["originator"] as? String ?? ""
                    guard origin.isEmpty || ["Codex Desktop","jarvis_mac"].contains(origin) else {continue}
                }
                let path=item["cwd"] as? String ?? ""
                let title=(item[codex ? "name":"title"] as? String) ?? (item["preview"] as? String ?? "")
                let fallback = agent == .dsh ? (path as NSString).lastPathComponent + " · " + String(id.prefix(8)) : agent.title
                let changed = dshFiles[id].flatMap {try? $0.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate}
                rows.append(.init(provider:agent,native:id,title:name(title,fallback:fallback),
                        folder:path.hasPrefix("/") ? URL(fileURLWithPath:path,isDirectory:true):WorkBridge.home,
                        updated:date(item["updatedAt"]) ?? changed ?? .distantPast))
            }
            guard let next=data["nextCursor"] as? String,!next.isEmpty,seen.insert(next).inserted,seen.count<20 else{break}
            cursor=next
        }
        return ordered(rows)
    }
    static func ordered(_ rows:[DesktopRecord])->[DesktopRecord] {
        rows.sorted {$0.updated == $1.updated ? $0.native<$1.native : $0.updated>$1.updated}
    }
    static func history(_ row: DesktopRecord) async throws -> [WorkLine] {
        switch row.provider {
        case .codex:
            return try await codexPage(row,cursor:nil).turns.flatMap(\.lines)
        case .antigravity:
            let data=try await query(.antigravity,mode:.replay(row.native,row.folder))
            if let lines=data["history"] as? [WorkLine], !lines.isEmpty { return lines }
            return try await Task.detached(priority:.utility){try agyHistory(row.native)}.value
        case .dsh: return try await Task.detached(priority:.utility){try DSHHistory.lines(row)}.value
        case .claude: return try await Task.detached(priority:.utility){try claudeHistory(row)}.value
        }
    }
    static func codexPage(_ row:DesktopRecord,cursor:String?) async throws -> DesktopCodexHistory.Page {
        guard row.provider == .codex else {throw WorkIssue.authorization}
        let data=try await query(.codex,mode:.turns(row.native,cursor:cursor))
        return try DesktopCodexHistory.Page(data)
    }
    static func messages(_ turns:[Obj]) -> [WorkLine] {
        var result=[WorkLine]()
        for turn in turns.reversed() {
            for item in turn["items"] as? [Obj] ?? [] {
                let mine=item["type"] as? String == "userMessage"
                guard mine || (item["type"] as? String == "agentMessage" && item["phase"] as? String != "commentary") else{continue}
                let content=(item["content"] as? [Obj] ?? []).compactMap{$0["text"] as? String}.joined(separator:"\n")
                let text=clean(item["text"] as? String ?? content)
                if !text.isEmpty { result.append(.init(sentAt:date(turn[mine ? "startedAt":"completedAt"]),mine:mine,text:text)) }
            }
        }
        return result
    }
    static func appendACP(_ update:Obj,to rows:inout [WorkLine]) {
        guard let type=update["sessionUpdate"] as? String,
              ["user_message_chunk","agent_message_chunk"].contains(type),
              let part=update["content"] as? Obj,part["type"] as? String=="text",
              let text=part["text"] as? String,!text.isEmpty else{return}
        let mine=type=="user_message_chunk"
        if mine && ["/plan","/auto"].contains(text.trimmingCharacters(in:.whitespacesAndNewlines)){return}
        if let previous=rows.last, previous.mine==mine {
            guard previous.text.utf8.count<512*1024 else{return}
            rows[rows.count-1]=WorkLine(id:previous.id,sentAt:nil,mine:mine,text:previous.text+text)
        } else {
            if rows.count>=100 {rows.removeFirst()}
            rows.append(.init(sentAt:nil,mine:mine,text:text))
        }
    }
    static func agyHistory(_ id:String) throws->[WorkLine] {
        guard UUID(uuidString:id) != nil,id.utf8.count==36 else{throw WorkIssue.authorization}
        let path=WorkBridge.home.appendingPathComponent(".gemini/antigravity/conversation_summaries.db")
        let chunks=ConnectorBridge.rows(path,"""
            SELECT user_body,agent_body,user_step_byte_offsets,agent_step_byte_offsets
            FROM conversations_fts WHERE conversation_id='\(id)' AND archived=0 ORDER BY chunk_index DESC LIMIT 100
            """)
        var items=[Int:WorkLine]()
        for chunk in chunks.reversed() {
            guard chunk.count==4 else{continue}
            for i in 0...1 {
                let bytes=Data(chunk[i].utf8)
                guard let offsets=try? JSONDecoder().decode([[Int]].self,from:Data(chunk[i+2].utf8)),
                      offsets.allSatisfy({ $0.count==2 }) else{continue}
                for (index,pair) in offsets.enumerated() {
                    let start=pair[1],end=index+1<offsets.count ? offsets[index+1][1] : bytes.count
                    guard start>=0,end<=bytes.count,start<end,let body=String(data:bytes[start..<end],encoding:.utf8) else{continue}
                    let text=clean(body)
                    if !text.isEmpty {items[pair[0]]=WorkLine(sentAt:nil,mine:i==0,text:text)}
                }
            }
        }
        return items.keys.sorted().suffix(100).compactMap{items[$0]}
    }
    static func children(_ root:URL)->[URL] {
        ((try? FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:[.isSymbolicLinkKey],options:.skipsHiddenFiles)) ?? []).filter {
            (try? $0.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink)==false
        }
    }
    static func claudeRecords(home:URL=WorkBridge.home)->[DesktopRecord] {
        var rows=[DesktopRecord](),seen=Set<String>()
        for app in ["Claude-3p","Claude"] {
            let root=home.appendingPathComponent("Library/Application Support/"+app+"/claude-code-sessions")
            for dir in children(root).flatMap(children) {
                for file in children(dir) where file.pathExtension=="json" && file.lastPathComponent.hasPrefix("local_") {
                    let id=file.deletingPathExtension().lastPathComponent
                    guard UUID(uuidString:String(id.dropFirst(6))) != nil,
                          let data=try? LocalConnector.read(file,max:16_777_216),let item=WorkBridge.dict(data),
                          item["sessionId"] as? String==id,item["isArchived"] as? Bool != true,
                          seen.insert(id).inserted else{continue}
                    let cwd=item["cwd"] as? String ?? ""
                    rows.append(.init(provider:.claude,native:id,title:name(item["title"] as? String ?? "",fallback:"Claude Code"),
                        folder:cwd.hasPrefix("/") ? URL(fileURLWithPath:cwd):home,
                        updated:date(item["lastActivityAt"]) ?? date(item["createdAt"]) ?? .distantPast,
                        claudeID:item["cliSessionId"] as? String))
                }
            }
        }
        return ordered(rows)
    }
    static func claudeHistory(_ row:DesktopRecord)throws->[WorkLine] {
        guard let uid=row.claudeID,UUID(uuidString:uid) != nil else{return []}
        let root=WorkBridge.home.appendingPathComponent(".claude/projects")
        for dir in children(root) {
            let file=dir.appendingPathComponent(uid+".jsonl")
            guard let bytes=try? LocalConnector.read(file,max:32*1024*1024) else{continue}
            return bytes.split(separator:10).suffix(1000).compactMap { part -> WorkLine? in
                guard let item=WorkBridge.dict(Data(part)),item["sessionId"] as? String==uid,
                      item["isMeta"] as? Bool != true,item["isSidechain"] as? Bool != true,
                      let msg=item["message"] as? Obj,let role=msg["role"] as? String,
                      ["user","assistant"].contains(role), role==item["type"] as? String else{return nil}
                let value=msg["content"] as? String ?? (msg["content"] as? [Obj] ?? []).filter{$0["type"] as? String=="text"}.compactMap{$0["text"] as? String}.joined(separator:"\n")
                let text=clean(value)
                guard !text.isEmpty else {return nil}
                return WorkLine(sentAt:date(item["timestamp"]),mine:role=="user",text:text)
            }.suffix(100).map{$0}
        }
        return []
    }
}

/// Native turn IDs, not message bodies, identify overlapping Codex history pages.
/// Pages arrive newest first. The display and retained cursor run oldest first.
struct DesktopCodexHistory {
    struct Turn {
        let id:String
        let lines:[WorkLine]
    }
    struct Page {
        var turns=[Turn]()
        let next:String?
        init(_ data:WorkBridge.Dict) throws {
            guard let raw=data["data"] as? [WorkBridge.Dict] else {throw WorkIssue.failed}
            if let cursor=data["nextCursor"], !(cursor is NSNull), !(cursor is String) {throw WorkIssue.failed}
            let value=data["nextCursor"] as? String
            next=value?.isEmpty==false ? value : nil
            var seen=Set<String>()
            for row in raw.reversed() {
                guard let id=row["id"] as? String,!id.isEmpty else {throw WorkIssue.failed}
                if seen.insert(id).inserted { turns.append(Turn(id:id,lines:DesktopCatalog.messages([row]))) }
            }
        }
    }
    private(set) var turns=[Turn]()
    private(set) var next:String?
    private var consumed=Set<String>()
    var lines:[WorkLine] {turns.flatMap(\.lines)}

    @discardableResult mutating func apply(_ page:Page, cursor:String?) -> Bool {
        let existing=Dictionary(uniqueKeysWithValues:turns.map{($0.id,$0)})
        if let cursor {
            guard next==cursor,consumed.insert(cursor).inserted else{return false}
            turns.insert(contentsOf:page.turns.filter{existing[$0.id]==nil},at:0)
            next=page.next.flatMap {consumed.contains($0) ? nil : $0}
        } else {
            let ids=Set(page.turns.map(\.id))
            let retained=turns.firstIndex(where:{ids.contains($0.id)}) ?? 0
            if retained==0 {next=page.next;consumed.removeAll()}
            let latest=page.turns.map { turn -> Turn in
                if let old=existing[turn.id], old.lines.count==turn.lines.count,
                   zip(old.lines,turn.lines).allSatisfy({$0.mine==$1.mine && $0.text==$1.text}) { return old }
                return turn
            }
            turns=Array(turns.prefix(retained))+latest
        }
        return true
    }
}
