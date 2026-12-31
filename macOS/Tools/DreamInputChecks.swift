import CryptoKit
import Foundation
import SQLite3

/// Entirely synthetic data. No user's cache, recording, model or network is needed.
enum DreamInputChecks {
    enum Failure: Error { case failed(String) }

    static func run(root: URL) throws {
        let fm = FileManager.default
        let folder = root.appendingPathComponent("dream-inputs-" + UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let sec = 1_797_652_800  // 2026-12-19 04:00 UTC
        let ms = sec * 1000
        let start = Date(timeIntervalSince1970: Double(sec))
        let end = start.addingTimeInterval(7 * 86400)
        let stop = Int(end.timeIntervalSince1970) * 1000
        let stamp = "2026-12-19T12:00:00.123+08:00"

        func check(_ ok: Bool, _ message: String) throws {
            if !ok { throw Failure.failed(message) }
        }
        func file(_ path: String) throws -> URL {
            let url = folder.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            return url
        }
        func write(_ path: String, _ data: Any) throws {
            try JSONSerialization.data(withJSONObject: data).write(to: file(path))
        }
        func cache(_ path: String, _ script: String, suffix: String = ".sqlite3") throws {
            var db: OpaquePointer?
            defer { sqlite3_close(db) }
            guard sqlite3_open(try file(path + suffix).path, &db) == SQLITE_OK,
                sqlite3_exec(db, script, nil, nil, nil) == SQLITE_OK
            else { throw Failure.failed(path) }
        }
        func read(_ ids: Set<String>) throws -> DreamInputBatch {
            try DreamInputs.read(root: folder, sources: ids, start: start, end: end, project: folder)
        }
        let shared = ["gmail", "imap", "eml", "notion", "calendar", "usage", "zoom", "tencent-meeting"]
        var schema = """
            CREATE TABLE state(source TEXT PRIMARY KEY,last_ok TEXT,last_error TEXT);
            CREATE TABLE records(source TEXT,id TEXT,stamp TEXT,payload TEXT,PRIMARY KEY(source,id));
            """
        for id in shared {
            let s = (["zoom": "zoom-local", "tencent-meeting": "tencent-report"][id] ?? id) + ":default"
            schema += """
                INSERT INTO state VALUES('\(s)','\(stamp)',NULL);
                INSERT INTO records VALUES
                    ('\(s)','a','\(stamp)','{"title":"计划","body":"内容","meta":{"sent":true,"attachments":["FORBIDDEN"]}}'),
                    ('\(s)','b','\(stamp)','{"body":"FORBIDDEN","meta":{"private":true}}'),
                    ('\(s)','c','2020-01-01T00:00:00Z','{"title":"FORBIDDEN"}');
                """
        }
        try cache("connectors/records", schema)
        for id in ["messages", "whatsapp"] {
            try cache(
                id + "/events",
                """
                CREATE TABLE events(chat_id,id,chat,ts,mine,body,attachment,kind);
                INSERT INTO events VALUES
                    ('a','1','聊天',\(ms),1,'你好',0,'text'),
                    ('a','2','聊天',\(ms-1),1,'FORBIDDEN',0,'text'),
                    ('a','3','聊天',\(stop),1,'FORBIDDEN',0,'text'),
                    ('a','4','聊天',\(ms),1,'FORBIDDEN',1,'text');
                """)
        }
        try cache(
            "feishu/messages",
            """
            CREATE TABLE messages(id,ts,mine,chat,sender,kind,deleted,text);
            CREATE TABLE chats(id,name,active,error);
            CREATE TABLE account(uid);
            INSERT INTO account VALUES('me');
            INSERT INTO chats VALUES('a','群聊',1,NULL),('b','已取消',0,NULL);
            INSERT INTO messages VALUES
                ('a',\(stop-1),0,'a','other','text',0,'会议'),
                ('b',\(ms),1,'b','me','text',0,'FORBIDDEN'),
                ('c',\(ms),1,'a','me','text',1,'FORBIDDEN'),
                ('d',\(ms),0,'a','me','text',0,'FORBIDDEN');
            """)
        try cache(
            "browser/visits",
            """
            CREATE TABLE visits(profile,id,ts,host,title,remote,url);
            CREATE TABLE progress(profile,error);
            INSERT INTO visits VALUES
                ('p',1,\(ms),'test.invalid','标题',0,'FORBIDDEN'),
                ('p',2,\(ms),'test.invalid','FORBIDDEN',1,''),
                ('q',3,\(ms),'test.invalid','FORBIDDEN',0,'');
            INSERT INTO progress VALUES('p',NULL);
            """)
        try cache(
            "github/events",
            """
            CREATE TABLE events(repo,id,ts,mine,title,body);
            CREATE TABLE repos(id,name,active,error);
            INSERT INTO repos VALUES('a','测试',1,NULL),('b','禁用',0,NULL);
            INSERT INTO events VALUES
                ('a','event',\(ms),1,'提交','token=FORBIDDEN'),
                ('b','event',\(ms),1,'FORBIDDEN','');
            """)
        try cache(
            "x/events",
            """
            CREATE TABLE events(account,kind,id,published,first_seen,last_seen,author,body,source);
            INSERT INTO events VALUES
                ('me','post','a',\(ms),\(ms),\(ms),'me','帖子','archive'),
                ('me','like','b',\(ms),\(ms),\(ms),'other','FORBIDDEN','archive'),
                ('me','like','c',\(ms),\(ms-1),\(ms),'other','FORBIDDEN','extension'),
                ('me','history','d',\(ms),\(ms),\(ms),'other','FORBIDDEN','extension'),
                ('other','post','e',\(ms),\(ms),\(ms),'other','FORBIDDEN','extension');
            """)
        try write("x/settings.json", ["account": "me", "kinds": ["post", "like"]] as [String: Any])
        try cache(
            "codex/refs",
            """
            CREATE TABLE threads(id,host,cwd,updated,subagent,history);
            INSERT INTO threads VALUES
                ('native','local','/FORBIDDEN/工程',\(ms),0,'FORBIDDEN'),
                ('remote','server','/FORBIDDEN',\(ms),0,'FORBIDDEN'),
                ('sub','local','/FORBIDDEN',\(ms),1,'FORBIDDEN');
            """)
        try cache(
            "local_agents/refs",
            """
            CREATE TABLE refs(kind,id,project,updated,ready);
            CREATE TABLE links(label,alias,kind,id);
            INSERT INTO refs VALUES
                ('orca','alias','/linked',\(ms),1),('orca','other','/FORBIDDEN/工程',\(ms),1),
                ('antigravity','ag','/FORBIDDEN/工程',\(ms),1),('claude','cc','/FORBIDDEN/工程',\(ms),1),
                ('claude','bad','/FORBIDDEN',\(ms),0);
            INSERT INTO links VALUES('orca','alias','codex','native');
            """)
        let all = Set(
            shared + [
                "messages", "whatsapp", "feishu", "browser", "github", "x", "codex", "claude", "antigravity", "orca",
            ])
        let batch = try read(all.union(["wechat"]))
        try check(batch.unavailable.isEmpty, "Unexpected missing source: \(batch.unavailable)")
        try check(batch.rows.count == 18 && Set(batch.rows.map(\.source)) == all, "Expected one entry per source")
        try check(batch.rows.map(\.date) == batch.rows.map(\.date).sorted(), "Ordering")
        try check(
            batch.rows.first?.date == start
                && batch.rows.last?.date == Date(timeIntervalSince1970: Double(stop - 1) / 1000), "Bounds")
        try check(
            !batch.rows.contains { ($0.title + $0.text).contains("FORBIDDEN") },
            "Private, disabled, deleted, remote or secret data leaked")
        try check(batch.undated == ["x": 1], "Do not date archive likes by import or publication")
        try check(
            batch.rows.first { $0.source == "gmail" }?.date == Date(timeIntervalSince1970: Double(ms + 123) / 1000),
            "Time zone and fractions")
        try check(try read(["orca"]).rows.count == 2, "Do not suppress an alias without its native record")
        try check(try read(all).rows.map(\.ref) == batch.rows.map(\.ref), "Deterministic references")
        try check(try read([]).rows.isEmpty, "Disabled sources")
        try check(try read(["unsupported"]).unavailable == ["unsupported"], "No unknown provider")
        let hashed = SHA256.hash(data: Data("a".utf8)).map { String(format: "%02x", $0) }.joined()
        try cache(
            "connectors/records",
            """
            INSERT INTO records VALUES
                ('zoom-local:default','file-unknown','\(stamp)','{"title":"FORBIDDEN","meta":{"time_basis":"file_mtime"}}'),
                ('zoom-local:default','invite-\(hashed)','\(stamp)','{"title":"镜像日程"}'),
                ('zoom-local:default','usage-a','\(stamp)','{"title":"镜像前台使用"}'),
                ('tencent-report:default','usage-\(hashed)','\(stamp)','{"title":"镜像前台使用"}');
            """)
        let meetings = try read(all)
        try check(
            meetings.rows.count == 18 && meetings.undated["zoom"] == 1, "Skip mirrors and file modification time")
        // The requested source set is also an access boundary. Model an absent native row
        // independently of a revoked grant, as when an upstream cache window rolls forward.
        try cache("connectors/records", """
            UPDATE records SET stamp='2020-01-01T00:00:00Z'
            WHERE source IN ('calendar:default','usage:default') AND id='a';
            """)
        let authorized = try read(["zoom","calendar","usage"])
        try check(authorized.rows.count == 3 && authorized.rows.allSatisfy { $0.source == "zoom" }
            && Set(authorized.rows.map(\.title)) == ["计划","镜像日程","镜像前台使用"]
            && authorized.unavailable.isEmpty, "Keep meeting evidence without native source")
        let onlyCalendar = try read(["zoom","calendar"])
        let onlyUsage = try read(["zoom","usage"])
        let revoked = try read(["zoom"])
        try check(onlyCalendar.rows.count == 2 && Set(onlyCalendar.rows.map(\.title)) == ["计划","镜像日程"],
                  "Do not reintroduce usage via local meeting cache")
        try check(onlyUsage.rows.count == 2 && Set(onlyUsage.rows.map(\.title)) == ["计划","镜像前台使用"],
                  "Do not reintroduce calendar via local meeting cache")
        try check(revoked.rows.map(\.title) == ["计划"] && revoked.undated["zoom"] == 1,
                  "Revoking both linked sources keeps independent recordings only")
        try check(try read(["tencent-meeting"]).rows.count == 2, "Preserve independent attendance reports")
        try cache("connectors/records", """
            UPDATE records SET stamp='\(stamp)' WHERE source IN ('calendar:default','usage:default') AND id='a';
            """)
        let empty = try DreamInputs.read(
            root: folder, sources: ["messages"], start: end, end: end.addingTimeInterval(1))
        try check(empty.rows.count == 1 && empty.unavailable.isEmpty, "Next window has exact boundary")
        let none = try DreamInputs.read(
            root: folder, sources: ["messages"], start: end.addingTimeInterval(1), end: end.addingTimeInterval(2))
        try check(none.rows.isEmpty && none.unavailable.isEmpty, "Empty cache range")
        try Data().write(to: file("messages/paused"))
        try check(try read(["messages"]).unavailable == ["messages"], "Paused")
        try fm.removeItem(at: file("whatsapp/events.sqlite3"))
        try check(try read(["whatsapp"]).unavailable == ["whatsapp"], "Missing cache")
        try cache("connectors/records", "UPDATE state SET last_error='failure' WHERE source='gmail:default';")
        try check(try read(["gmail"]).unavailable == ["gmail"], "Failed sync")

        // Enough rows to catch accidental LIMIT, OFFSET, or same-time cursor loss.
        try cache(
            "github/events",
            """
            WITH RECURSIVE sequence(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM sequence WHERE n < 1203)
            INSERT INTO events SELECT 'a',n,\(ms),0,'记录','正文' FROM sequence;
            """)
        let many = try read(["github"])
        try check(many.rows.count == 1204 && Set(many.rows.map(\.ref)).count == 1204, "Read every row")
        let epoch = start.timeIntervalSinceReferenceDate
        // A quote belongs to the named author. Only the text typed below it
        // may become first-party evidence, even if the code fills the budget.
        let shortQuote = TranscriptQuote.Reference.code("let x = 1", language: "swift", by: "MemoraX Work", english: true).prefix
        let longQuote = TranscriptQuote.Reference.code(
            String(repeating: "let abc = 1\n", count: 300), language: "swift", by: "MemoraX Work", english: false
        ).prefix
        let quotedTurns = [
            shortQuote + "短引用", longQuote + "下周五我要交付样机", longQuote + shortQuote + "多段引用",
            longQuote.trimmingCharacters(in: .whitespacesAndNewlines), shortQuote + "   ", "> 普通引用",
        ]
        let questions = quotedTurns.map { text in
            ["user": true, "text": text, "time": epoch, "id": UUID().uuidString] as [String: Any]
        }
        try write("desktop/desk-v1.json", ["chats": [["entries": questions]]])
        let context = try read([])
        try check(
            context.rows.count == 4 && context.clipped == 0 && context.rows.allSatisfy { $0.mine == true }
                && Set(context.rows.map(\.text)) == ["短引用", "下周五我要交付样机", "多段引用", "> 普通引用"],
            "Quoted code must not displace or masquerade as user evidence")
        try write(
            "desktop/desk-v1.json",
            [
                "chats": [
                    [
                        "entries": [
                            ["user": true, "text": "输入", "time": epoch, "id": UUID().uuidString],
                            ["user": false, "text": "FORBIDDEN", "time": epoch, "id": UUID().uuidString],
                        ]
                    ]
                ],
                "notes": [String(sec): "日记"],
                "todos": [
                    ["id": UUID().uuidString, "created": epoch, "text": "待办"],
                    ["id": UUID().uuidString, "created": epoch - 1, "finished": epoch, "text": "已完成"],
                    ["id": UUID().uuidString, "created": epoch, "text": "FORBIDDEN", "insight": [:]],
                    [
                        "id": UUID().uuidString, "created": epoch - 2, "finished": epoch, "dreamManaged": true,
                        "text": "FORBIDDEN",
                    ],
                    [
                        "id": UUID().uuidString, "created": epoch - 2, "finished": epoch, "dreamFinished": epoch,
                        "text": "FORBIDDEN",
                    ],
                    [
                        "id": UUID().uuidString, "created": epoch, "text": "FORBIDDEN",
                        "proofs": [["appID": "jarvis"]],
                    ],
                ],
                "tracking": ["results": [["text": "FORBIDDEN", "date": epoch]]],
            ] as [String: Any])
        let path = try file("custom.json")
        try write(
            "custom.json",
            [
                "records": [
                    ["title": "导入", "summary": String(repeating: "长文", count: 1000), "timestamp": stamp],
                    ["title": "导入", "summary": "事件", "timestamp": ms],
                    ["title": "导入", "summary": "事件", "timestamp": ms],
                    ["title": "导入", "summary": "FORBIDDEN", "timestamp": "2026-12-19"],
                    ["title": "导入", "summary": "FORBIDDEN"],
                ]
            ])
        try LocalConnector(
            id: "local-test", name: "模拟", scope: "导入测试", guide: "FORBIDDEN", agent: "FORBIDDEN",
            sourcePath: path.path, synced: start, count: 5
        ).save(root: folder, adding: true)
        let segment = #"{"id":"s1","audio":"mock/2026-12-19/11-59-59.m4a","offset_s":1,"bucket":"我","text":"录音"}"#
        try Data(segment.utf8).write(to: file("录音整理/实验-1/reference/segments.jsonl"))
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = .current
        let local = calendar.date(from:DateComponents(year:2026,month:12,day:19,hour:12))!
        let localBatch = try DreamInputs.read(root:folder,sources:["audio"],start:local.addingTimeInterval(-2),
            end:local.addingTimeInterval(2),project:folder)
        try check(localBatch.rows.first { $0.source == "audio" }?.date == local, "Local recording date")
        try Data("Asia/Shanghai\n".utf8).write(to:file("录音整理/time-zone.txt"))
        let extra = try read(["local-test", "audio"])
        try check(extra.unavailable.isEmpty, "Missing desktop, snapshot or audio: \(extra.unavailable)")
        try check(
            extra.rows.count == 7
                && Set(extra.rows.map(\.source)) == ["jarvis", "notes", "todos", "audio", "local-test"],
            "Additional sources")
        try check(extra.rows.first { $0.source == "audio" }?.date == start, "Recording time plus offset")
        try check(extra.undated == ["local-test": 2] && extra.clipped == 1, "Undated and clipped records")
        try check(
            !extra.rows.contains { $0.text.contains("FORBIDDEN") },
            "AI response, generated work or undated import re-entered")

        try write(
            "录音整理/实验-20261219/lunch/coverage.json",
            [
                ["file": "12-00-00.m4a", "start": 0, "end": 12, "note": "观察一"],
                ["file": "12-00-00.m4a", "start": 0, "end": 12, "note": "观察二"],
                ["file": "11-59-59.m4a", "start": 0, "end": 20, "note": "FORBIDDEN"],
            ] as [[String: Any]])
        try Data("**00:10　不确定**　FORBIDDEN".utf8).write(to: file("录音整理/未标时逐字稿.md"))
        let draft = "mock/2026-12-19/12-10-00.m4a\n**00:00:01　约 12:10:01　我**　另一个旧稿"
        try Data(draft.utf8).write(to: file("录音整理/另一份逐字稿.md"))
        try Data(draft.replacingOccurrences(of: "12-10-00", with: "11-59-59").utf8).write(to: file("录音整理/旧稿镜像逐字稿.md"))
        let recording = try read(["audio"])
        let audio = recording.rows.filter { $0.source == "audio" }
        try check(audio.count == 3 && recording.undated["audio"] == 1, "Dated markdown fallback and undated draft")
        try check(
            audio.contains { $0.mine == nil && $0.text.contains("观察一") && $0.text.contains("观察二") },
            "One observation per interval")

        let codex = UUID().uuidString
        let orca = UUID().uuidString
        let claude = UUID().uuidString
        let simulated = UUID().uuidString
        let history = ".codex/thread_history_1.sqlite"
        let journal = "Library/Application Support/orca/agent-session-domain.db"
        let log = ".claude/projects/fake/\(claude).jsonl"
        let late = stop + 1000
        try cache(
            "codex/refs",
            """
            INSERT INTO threads VALUES
                ('\(codex)','local','/demo/工作',\(late),0,'\(try file(history).path)'),
                ('\(simulated)','local','/tmp/Jarvis-QA-test',\(late),0,'\(try file(history).path)');
            """)
        try cache(
            history,
            """
            CREATE TABLE thread_items(thread_id, rollout_ordinal, item_type, created_at_ms, item_json);
            INSERT INTO thread_items VALUES
                ('\(codex)',1,'userMessage',\(ms),'{"type":"userMessage","content":[{"type":"text","text":"任务一"},{"type":"tool_result","text":"FORBIDDEN"}]}'),
                ('\(codex)',2,'userMessage',\(ms-1),'{"type":"userMessage","content":[{"type":"text","text":"FORBIDDEN"}]}'),
                ('\(codex)',3,'userMessage',\(stop),'{"type":"userMessage","content":[{"type":"text","text":"FORBIDDEN"}]}'),
                ('\(codex)',4,'agentMessage',\(ms),'{"type":"userMessage","content":[{"type":"text","text":"FORBIDDEN"}]}'),
                ('\(codex)',5,'userMessage',\(ms),'{"type":"userMessage","content":[{"type":"text","text":"token=FORBIDDEN"}]}'),
                ('\(codex)',6,'userMessage',\(ms),'{"type":"userMessage","content":[{"type":"text","text":"You are Jarvis. FORBIDDEN"}]}'),
                ('\(codex)',7,'userMessage',\(ms),'{"type":"userMessage","content":[{"type":"text","text":"<appshot id=0>FORBIDDEN</appshot>## My request: 我的问题"}]}'),
                ('\(simulated)',8,'userMessage',\(ms),'{"type":"userMessage","content":[{"type":"text","text":"FORBIDDEN"}]}');
            """, suffix: "")
        try cache(
            "local_agents/refs",
            """
            ALTER TABLE refs ADD COLUMN path;
            ALTER TABLE refs ADD COLUMN lookup;
            ALTER TABLE refs ADD COLUMN origin;
            ALTER TABLE refs ADD COLUMN parent;
            INSERT INTO refs VALUES
                ('orca','\(orca)','/demo/工作',\(late),1,NULL,'\(try file(journal).path)','codex',NULL),
                ('claude','\(claude)',NULL,\(late),1,'\(try file(log).path)',NULL,'claude-code',NULL);
            INSERT INTO links VALUES('orca','\(orca)','codex','\(codex)');
            """)
        try cache(
            journal,
            """
            CREATE TABLE agent_session_records(session_id,adopted_native_id,record_json);
            CREATE TABLE journal_chat_state(session_id,epoch);
            CREATE TABLE journal_items(session_id,epoch,ordinal,kind,hidden,root,subagent_row,message_role,payload_json);
            INSERT INTO agent_session_records VALUES('\(orca)','\(codex)','{"provider":"codex"}');
            INSERT INTO journal_chat_state VALUES('\(orca)',1);
            INSERT INTO journal_items VALUES
                ('\(orca)',1,1,'message',0,1,0,'user','{"observedAt":\(ms),"body":{"role":"user","blocks":[{"type":"text","text":"任务一"}]}}'),
                ('\(orca)',1,2,'message',0,1,0,'user','{"observedAt":\(ms+100),"body":{"role":"user","blocks":[{"type":"text","text":"任务二"}]}}'),
                ('\(orca)',1,3,'message',1,1,0,'user','{"observedAt":\(ms),"body":{"role":"user","blocks":[{"type":"text","text":"FORBIDDEN"}]}}'),
                ('\(orca)',1,4,'message',0,1,1,'user','{"observedAt":\(ms),"body":{"role":"user","blocks":[{"type":"text","text":"FORBIDDEN"}]}}'),
                ('\(orca)',2,5,'message',0,1,0,'user','{"observedAt":\(ms),"body":{"role":"user","blocks":[{"type":"text","text":"FORBIDDEN"}]}}');
            """, suffix: "")
        let jsonl = """
            {"sessionId":"\(claude)","type":"assistant","timestamp":"\(stamp)","message":{"role":"assistant","content":"FORBIDDEN"}}
            {"sessionId":"\(claude)","type":"user","isSidechain":true,"timestamp":"\(stamp)","message":{"role":"user","content":"FORBIDDEN"}}
            {"sessionId":"\(claude)","type":"user","timestamp":"\(stamp)","message":{"role":"user","content":[{"type":"tool_result","text":"FORBIDDEN"}]}}
            {"sessionId":"\(claude)","type":"user","timestamp":"\(stamp)","message":{"role":"user","content":"任务三"}}
            """
        try Data(jsonl.utf8).write(to: file(log))
        func messages(_ ids: Set<String>, refs: Set<String>? = nil) throws -> DreamInputBatch {
            try DreamInputs.userMessages(root: folder, sources: ids, start: start, end: end, refs: refs)
        }
        let inputs = try messages(["codex", "orca", "claude"])
        try check(inputs.unavailable.isEmpty && inputs.rows.count == 4, "Native session read or mirror deduplication")
        try check(
            Set(inputs.rows.map(\.text)) == ["任务一", "任务二", "任务三", "我的问题"], "Scope, timestamps and visible user blocks"
        )
        try check(
            inputs.rows.allSatisfy { $0.sessionRef != nil && $0.mine == true }, "Link messages back to their sessions"
        )
        let allowed = Set(inputs.rows.filter { $0.source == "codex" }.compactMap(\.sessionRef))
        try check(try messages(["codex", "orca", "claude"], refs: allowed).rows.count == 2, "Reference filter")
        try check(try messages(["orca"]).rows.count == 2, "Only deduplicate against authorized native copies")
        try check(try messages(["codex"], refs: []).rows.isEmpty, "Empty reference scope")
        try Data().write(to: file("local_agents/paused"))
        try check(try messages(["orca", "claude"]).rows.isEmpty, "Paused session provider")
        try fm.removeItem(at: file(history))
        try fm.createSymbolicLink(at: file(history), withDestinationURL: file(journal))
        try check(try messages(["codex"]).unavailable == ["codex"], "Reject a substituted file")
    }
}
