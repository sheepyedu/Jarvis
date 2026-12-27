import AppKit
import SwiftUI

/// Mixed-provider request. No visible window or real service operations.
@main @MainActor enum WorkDispatchViewChecks {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        let fm = FileManager.default
        let area = fm.temporaryDirectory.appendingPathComponent("Work UI " + UUID().uuidString)
        try fm.createDirectory(at: area, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: area) }
        let out = CommandLine.arguments.dropFirst().first.map { URL(fileURLWithPath: $0) } ?? area
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        let app = JarvisStore(dataFolder: area.appendingPathComponent("desktop"))
        app.account = WorkAccount(signedIn: true)
        let work = WorkSession.shared
        work.update(agent: .codex, directory: area)
        let chat = ChatLog(entries: [Entry(user: true, text: "Help me audit the exhibition checklist")])
        app.desk.chats = [chat]
        app.workDraft = "Unsent draft"
        let workflow = UUID()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 854, height: 555), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        func render<V: View>(_ body: V, size: NSSize, name: String, english: Bool) async throws {
            let frame = NSRect(origin: .zero, size: size)
            let view = NSHostingView(
                rootView: body.background(Color(nsColor: .windowBackgroundColor))
                    .environmentObject(app).environment(\.locale, app.locale)
                    .environment(\.colorScheme, english ? .dark : .light).environment(\.controlActiveState, .active))
            window.appearance = NSAppearance(named: english ? .darkAqua : .aqua)
            window.contentView = nil
            window.setContentSize(size)
            view.frame = frame
            window.contentView = view
            try await Task.sleep(for: .milliseconds(["workspace-live","boards","workspace","workspace-en"].contains(name) ? 3400 : 380))
            view.layoutSubtreeIfNeeded()
            precondition(view.bounds.size == size && !window.isVisible, "\(name) unexpected \(view.bounds.size), expected \(size)")
            let image = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                bitsPerPixel: 0)!
            window.effectiveAppearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in: frame, to: image) }
            try image.representation(using: .png, properties: [:])!.write(
                to: out.appendingPathComponent(name + ".png"))
        }
        for english in [false, true] {
            app.english = english
            let code = english ? "en" : "zh"
            work.launches = []
            let sample =
                english
                ? [
                    "Check the exhibition checklist against the gallery layout", "Review the draft for readability",
                    "Combine open items and identify next steps", "Double-check the exhibition signage",
                ] : ["核对展览清单与现场动线", "复核海报文案和表格可读性", "整理尚待确认的事项，给出下一步建议", "再次核对展厅标牌"]
            for (i, agent) in WorkAgent.allCases.enumerated() {
                let phase: WorkLaunch.Status = i == 0 ? .succeeded : (i == 1 ? .failed : .running)
                let item = WorkLaunch(
                    id: UUID(), parent: workflow, chat: chat.id, profile: WorkLaunch.profileID(app.home),
                    question: chat.entries[0].id,
                    round: i == 2 ? 2 : 1, request: nil, signature: "mock", provider: agent.rawValue,
                    directory: URL(fileURLWithPath: "/Demo/Exhibition/Mock"), level: "restricted", text: sample.indices.contains(i) ? sample[i] : agent.title,
                    status: phase, failure: i == 1 ? "timeout" : nil)
                work.launches.append(item)
            }
            try await render(
                WorkView().padding(10).frame(width: 734, height: 584), size: NSSize(width: 734, height: 584),
                name: code + "-summary", english: english)
            let child = WorkSession(defaults: work.defaults)
            child.restoreReceipt(work.launches.last!, app: app)
            child.active = true
            WorkTabs.shared.other.append(child)
            WorkTabs.shared.selected = child.tab
            try await render(
                WorkView().padding(10), size: NSSize(width: 854, height: 555), name: code + "-running",
                english: english)
            var entry = work.launches.last!
            entry.status = .succeeded
            entry.result =
                english
                ? "## Open items\n\n- **Lighting** — verify glare at noon.\n- **Labels** — confirm final print size."
                : "## 待确认的事项\n\n- **灯光**　中午复核玻璃处的反光。\n- **说明牌**　确认最终印刷尺寸。"
            entry.finished = Date()
            work.launches[work.launches.count - 1] = entry
            child.active = false
            child.lines.append(WorkLine(mine: false, text: entry.result!))
            try await render(
                WorkView().padding(10), size: NSSize(width: 854, height: 555), name: code + "-completed",
                english: english)
            WorkTabs.shared.close(child)
            precondition(app.workDraft == "Unsent draft" && work.lines.isEmpty && work.workers.isEmpty)
        }
        app.english = false
        work.launches = []
        app.workDraft = ""
        let tabs = WorkTabs.shared
        let inherited = [
            "ANTHROPIC_API_KEY": "synthetic-a", "OPENAI_API_KEY": "synthetic-b", "UNRELATED": "never",
            "ANTHROPIC_BASE_URL": "https://example.invalid",
        ]
        precondition(WorkLoginScope.values("claude", in: inherited)["ANTHROPIC_API_KEY"] == "synthetic-a")
        precondition(WorkLoginScope.values("claude", in: inherited)["OPENAI_API_KEY"] == nil)
        precondition(
            WorkLoginScope.values("orca", in: inherited).isEmpty
                && WorkLoginScope.values("agy", in: inherited).isEmpty)
        let scoped = WorkLoginScope.inheritedAPI(inherited)!
        precondition(!WorkLoginScope.workArgs(["app-server"], endpoint: scoped).joined().contains(scoped.key))
        var invalid = inherited
        invalid["OPENAI_BASE_URL"] = "http://bad.invalid"
        precondition(WorkLoginScope.inheritedAPI(invalid) == nil)
        let login = WorkBridge.codexAccount(
            Data(
                """
                {"id":2,"result":{"account":{"type":"apiKey"}}}
                {"id":4,"result":{"config":{"model":"demo","model_reasoning_effort":"high","service_tier":"priority"}}}
                """.utf8))
        precondition(login.apiLogin && login.preferred?.tier == "priority")
        let autoPrefs = UserDefaults(suiteName: "work-test-" + UUID().uuidString)!
        WorkDiscovery.shared.adopt(login, .codex, defaults: autoPrefs)
        let providerSession = WorkSession(defaults: autoPrefs)
        precondition(providerSession.options.model == "demo")
        providerSession.options = .standard(.codex)
        WorkDiscovery.shared.adopt(login, .codex, defaults: autoPrefs)
        precondition(WorkOptions.load(.codex, autoPrefs) == .standard(.codex))
        // Stop freezes the queue; drafts and references cannot follow a provider change.
        var sent = [String]()
        let lane = WorkSession(defaults: autoPrefs) { body, _, _, _, _ in
            let value = body.components(separatedBy: "Current request:\n").last ?? body
            sent.append(value)
            try await Task.sleep(for: .milliseconds(30))
            return "ack"
        }
        lane.update(agent: .codex, directory: area)
        lane.draft = "source only"
        lane.attach([area])
        lane.update(agent: .claude, directory: area)
        precondition(lane.draft.isEmpty && lane.files.isEmpty && lane.unsettled)
        lane.update(agent: .codex, directory: area)
        precondition(lane.draft == "source only" && lane.files == [area] && lane.savedDrafts.isEmpty)
        lane.removeFiles()
        lane.draft = ""
        precondition(lane.submit("one", english: false))
        precondition(lane.enqueue("two", english: false))
        precondition(lane.enqueue("three", english: false))
        for _ in 0..<80 where lane.active { try await Task.sleep(for: .milliseconds(10)) }
        precondition(sent == ["one", "two", "three"] && lane.followUps.isEmpty)
        precondition(lane.submit("interrupted", english: false))
        precondition(lane.enqueue("after", english: false))
        lane.cancel()
        precondition(!lane.active && lane.queuePaused && lane.followUps.count == 1)
        lane.nextCard()
        precondition(!lane.active)
        lane.queuePaused = false
        lane.nextCard()
        for _ in 0..<30 where lane.active { try await Task.sleep(for: .milliseconds(10)) }
        precondition(sent.last == "after" && sent.filter { $0 == "after" }.count == 1)
        print("PASS follow-ups in order, pause after stop, resume once, per-provider draft and attachment isolation")
        precondition(lane.enqueue("A", english:false) && lane.enqueue("B", english:false))
        let idA = lane.followUps[0].id, idB = lane.followUps[1].id
        precondition(lane.moveCard(idB, to:idA) && lane.followUps.first?.id == idB)
        lane.followUps[0].guiding = true
        precondition(!lane.moveCard(idA,to:idB) && !lane.reviseCard(idB, text:"during handoff"))
        lane.finishSteer(idB, turn:lane.runID, acknowledged:nil)
        lane.queuePaused = false
        lane.nextCard()
        precondition(lane.queuePaused && lane.followUps.first?.unconfirmed == true && !lane.active)
        precondition(lane.reviseCard(idB,text:"B approved"))
        lane.queuePaused = false
        lane.nextCard()
        for _ in 0..<80 where lane.active { try await Task.sleep(for:.milliseconds(10)) }
        precondition(sent.suffix(2) == ["B approved","A"] && lane.followUps.isEmpty)
        precondition(!lane.tty.stage("/theme\n/exit",for:.codex))
        precondition(!lane.tty.stage("/theme",for:.antigravity))
        precondition(lane.tty.stage("/theme",for:.codex) && lane.tty.showing && !lane.tty.running)
        precondition(!lane.tty.canInput)
        lane.tty.insertCommand()
        precondition(lane.tty.pendingCommand == "/theme") // Do not consume it while the PTY is unavailable.
        precondition(!lane.tty.stage("/config",for:.codex) && lane.tty.pendingCommand == "/theme")
        lane.tty.discard()
        precondition(lane.tty.pendingCommand == nil)
        precondition(ChatCommand.literalACP("example /schedule next /tmp/path") == "example /\u{200b}schedule next /tmp/path")
        print("PASS queue reorder, receipt pause, edit, resume, terminal staging, ACP embedded command escaping")
        let qaPacket: NativeQuestionContinuation.Object = ["id":"call_A","type":"agentMessage","delivery":"async",
            "questions":[["title":"Choose","options":["A","B"]]]]
        let asyncForm = NativeQuestionContinuation.codex(qaPacket)!
        precondition(asyncForm.fields[0].id == #"["request_user_input_async","call_A",0]"#)
        let answer = asyncForm.message([asyncForm.fields[0].id:"B"])!
        precondition(answer.contains("<send_user_message_question_reply>") && answer.contains(#""answer":"B""#))
        precondition(NativeQuestionContinuation.codex(["text":"<send_user_message_question_reply>"]) == nil)
        precondition(!NativeQuestionContinuation.missingQuestionHook(["type":"tool_result","is_error":true,"content":"permission denied"]))
        print("PASS Codex asynchronous reply correlation, malformed payload and permission-denial rejection")
        var inspection = [String]()
        let compact = WorkSession(defaults:autoPrefs) { body,_,_,_,_ in
            inspection.append(body)
            return inspection.count == 2 ? "Persisted summary." : "Ack."
        }
        compact.update(agent:.antigravity,directory:area)
        for prompt in ["First topic /schedule","/compact","Last topic"] {
            precondition(compact.submit(prompt,english:true))
            for _ in 0..<100 where compact.active { try await Task.sleep(for:.milliseconds(10)) }
        }
        precondition(inspection[0].contains("/\u{200b}schedule") && inspection[1].contains("First topic") &&
                     inspection[2].contains("Persisted summary.") && !inspection[2].contains("First topic"))
        precondition(compact.lines.count == 6)
        for skip in [true,false] {
            let driver = WorkRPC(folder:area,prompt:"question")
            let pipe = Pipe()
            let inbox = AgentQuestions.shared
            driver.inputDestination = .init(kind:.work,id:UUID())
            driver.open(pipe.fileHandleForWriting)
            driver.accept(["id":3,"result":["thread":["id":"root"]]])
            driver.accept(["method":"turn/started","params":["threadId":"root","turn":["id":"turn"]] as WorkRPC.Obj])
            var payload = qaPacket
            payload["text"] = "Pick one"
            payload["phase"] = "final_answer"
            for thread in ["other","root","root"] {
                driver.accept(["method":"item/completed","params":["threadId":thread, "turnId":"turn","item":payload] as WorkRPC.Obj])
            }
            for _ in 0..<100 where inbox.queue.isEmpty { try await Task.sleep(for:.milliseconds(10)) }
            guard inbox.queue.count == 1, let form=inbox.queue.first,let skipForm=form.skip else {preconditionFailure("missing async prompt")}
            driver.accept(["method":"turn/completed","params":["threadId":"root","turn":["id":"turn","status":"completed"]] as WorkRPC.Obj])
            precondition(!driver.canGuide)
            if skip {
                skipForm()
                inbox.dismiss(form.id)
                let text = try driver.result()
                precondition(text == "Pick one")
            } else {
                driver.closeQuestions()
                let stale = await form.respond([form.questions[0].id:"B"])
                precondition(!stale)
            }
            for _ in 0..<100 where !inbox.queue.isEmpty { try await Task.sleep(for:.milliseconds(10)) }
            precondition(inbox.queue.isEmpty)
        }
        print("PASS scoped compaction, async question skip, cancellation, duplicate suppression, stale answer rejection")
        let relay = WorkPeerMCP(id: UUID())
        let fields: [String:Any] = ["ServerName": relay.name, "ToolName": "jarvis_team", "Arguments": ["action":"doc_list"]]
        var call: [String:Any] = ["toolCallId":"q1", "status":"pending", "args":fields, "rawInput":fields, "name":"call_mcp_tool"]
        var packet: [String:Any] = ["sessionId":"s0", "toolCall":call,
            "options":[["optionId":"always", "kind":"allow_always"],["optionId":"once","kind":"allow_once"]]]
        precondition(relay.boardPermission(packet, session:"s0") == "once")
        precondition(relay.boardPermission(packet, session:"s1") == nil)
        precondition(WorkPeerMCP(id:UUID()).boardPermission(packet, session:"s0") == nil)
        call["rawInput"] = ["ServerName":"other"]; packet["toolCall"] = call
        precondition(relay.boardPermission(packet, session:"s0") == nil)
        call["name"] = "shell"; call["rawInput"] = fields; packet["toolCall"] = call
        precondition(relay.boardPermission(packet, session:"s0") == nil)
        precondition(relay.claude.suffix(2) == ["--allowedTools", relay.claudeTool])
        try relay.open()
        let server = Task {
            await relay.serve { action, target, body, ticket in
                return action + ":" + target
            }
        }
        let bridged = await Task.detached {
            let method =
                #"{"id":1,"method":"tools/call","params":{"name":"jarvis_team","arguments":{"action":"read","target":"synthetic"}}}"#
            let obj = relay.response(method)
            let result = obj?["result"] as? WorkBridge.Dict
            return (result?["content"] as? [WorkBridge.Dict])?.first?["text"] as? String
        }.value
        server.cancel()
        relay.close()
        precondition(bridged == "read:synthetic")
        precondition(!fm.fileExists(atPath: relay.directory.path))
        let remoteChat = WorkRoute(environment: "fixture-remote", session: "orca_session_id:demo")
        let queued = try await WorkBridge.deliver("one request / 合成数据", to: remoteChat)
        precondition(queued.waiting && queued.route == remoteChat)
        let delayed = try await WorkBridge.wait(queued)
        precondition(delayed.waiting && delayed.state == "timed_out")
        let ended = try await WorkBridge.wait(delayed)
        precondition(ended.success && ended.route == remoteChat && ended.id == queued.id)
        let messages = try await WorkBridge.history(remoteChat)
        precondition(messages.first?.text == "fixture reply")
        print(
            "PASS provider credentials scoped, setup preserves overrides, peer MCP, paired Orca delivery, queue timeout, completion and readback"
        )
        let editor = WorkTextView(frame: .zero)
        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally() }
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 12, pixelsHigh: 9, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        memset(bitmap.bitmapData!, 210, bitmap.bytesPerRow * 9)
        let png = bitmap.representation(using: .png, properties: [:])!
        clipboard.setData(png, forType: .png)
        editor.bitmap = { work.pasteImage($0) }
        editor.accept = { work.attach($0) }
        precondition(editor.attach(from: clipboard))
        let temp = work.files[0]
        precondition(work.temporaryFiles.contains(temp))
        let pic = area.appendingPathComponent("image.png")
        try png.write(to: pic)
        var prefs = WorkOptions.standard(.codex)
        prefs.tier = "priority"
        work.options = prefs
        precondition(work.submit("TEAM_IMAGE", english: false, attachments: work.files))
        let ID = work.route
        let forbidden = await work.peer("read", "not-linked", "", "")
        precondition(forbidden == "not linked")
        for _ in 0..<300 where work.active { try await Task.sleep(for: .milliseconds(20)) }
        precondition(work.error == nil && !fm.fileExists(atPath: temp.path), work.error ?? "temp")
        precondition(work.latest?.children.count == 1 && work.latest?.children.first?.result == "child_result")
        precondition(
            work.latest?.children.first?.entries.first?.label == "Shell"
                && work.latest?.primary?.result == "CODEX_RESULT")
        let peer = WorkSession(defaults: autoPrefs) { prompt, _, _, _, _ in
            precondition(prompt.contains("A linked message") && !prompt.contains("Private draft"))
            return "handled a message"
        }
        peer.update(agent: .antigravity, directory: area)
        tabs.other.append(peer)
        work.connect(peer)
        peer.draft = "Private draft"
        peer.files = [pic]
        precondition(peer.route != work.route && work.links[peer.route] != nil)
        let reply = peer.receive("A linked message", from: ID)
        precondition(reply.hasPrefix("running") && peer.inbox.isEmpty)
        for _ in 0..<100 where peer.active { try await Task.sleep(for: .milliseconds(10)) }
        precondition(peer.lines.first?.peer?.sender == work.address && peer.lines.last?.text == "handled a message")
        precondition(peer.draft == "Private draft" && peer.files == [pic])
        let recipient = WorkSession(defaults: autoPrefs) { prompt, _, _, _, _ in
            precondition(prompt.contains("linked ping"))
            try await Task.sleep(for: .milliseconds(40))
            return "linked pong"
        }
        recipient.update(agent: .claude, directory: area)
        tabs.other.append(recipient)
        try await recipient.ensureBoard()
        try await work.ensureBoard()
        let hostBoard = try await work.node.call("doc.list")["items"] as! [JarvisNode.Object]
        let ownBoard = try await recipient.node.call("doc.list")["items"] as! [JarvisNode.Object]
        precondition(hostBoard.count == 1 && ownBoard.count == 1)
        let owned = hostBoard[0]["id"] as! String
        let ownedTitle = hostBoard[0]["title"] as! String
        precondition(UUID(uuidString: ownedTitle) != nil && owned != ownBoard[0]["id"] as? String)
        precondition(peer.connect(recipient))
        recipient.renameGroup("展览工作组")
        await WorkGroupBoards.flush()
        for member in [work, peer, recipient] {
            precondition(member.peerGroup?.name == "展览工作组" && member.localGroup.count == 3 &&
                         member.links.count == 2 && member.boardSyncIssue == false)
            let list = try await member.node.call("doc.list")["items"] as! [JarvisNode.Object]
            precondition(list.count == 2)
        }
        _ = try await recipient.node.call("doc.update", ["doc": owned, "section": "进度", "body": "已核对展厅平面图，入口需要补充方向标识。"])
        let snap = try recipient.updateSnapshot()
        precondition(snap.current.peerGroup?.id == peer.peerGroup?.id)
        let delivery = recipient.receive("linked ping", from: work.route, request: "once")
        let duplicate = recipient.receive("linked ping", from: work.route, request: "once")
        precondition(delivery.hasPrefix("running") && delivery == duplicate)
        precondition(recipient.receive("linked ping conflict", from: work.route, request: "once") == "request ID conflict")
        precondition(work.receive("recursive", from: recipient.route).contains("Already in this exchange"))
        let peerQueued = recipient.receive("linked ping follow-up", from: peer.route)
        precondition(peerQueued.hasPrefix("queued") && recipient.inbox.count == 1)
        for _ in 0..<300 where recipient.active { try await Task.sleep(for: .milliseconds(10)) }
        precondition(recipient.receipts.count == 2 && recipient.receipts.values.allSatisfy { $0.reply == "linked pong" && $0.state == "done" })
        precondition(recipient.lines.count == 4 && recipient.inbox.isEmpty)
        let wire = try JSONEncoder().encode(recipient.updateSnapshot())
        let restoredRecipient = try JSONDecoder().decode(WorkSession.UpdateSnapshot.self, from: wire)
        precondition(restoredRecipient.current.lines.first?.peer?.sender == work.address)
        precondition(restoredRecipient.current.lines[2].peer?.sender == peer.address)
        app.english = false
        let savedRows = [work.lines, peer.lines, recipient.lines]
        work.lines = [.init(mine:true,text:"核对展厅入口和动线")]
        peer.lines = [.init(mine:true,text:"整理标识清单")]
        let sampleSender = WorkPeerStamp(sender:work.address,provider:.codex,title:work.tabTitle,group:work.peerGroup?.id)
        recipient.lines = [.init(mine:true,text:"请核实主入口还需要增加哪些方向标识。",peer:sampleSender)]
        try await render(WorkTeamPanel(work: work, draft: .constant("")), size: .init(width: 650, height: 500), name: "peers", english: false)
        try await render(SharedWorkspacePanel(work: work), size: .init(width: 820, height: 605), name: "boards", english: false)
        try await render(WorkBubble(row: recipient.lines[0], agent: .claude, showFooter: true).padding(20).frame(width:660,height:220),
                         size: .init(width: 660, height: 220), name: "sender", english: false)
        work.lines = savedRows[0]
        peer.lines = savedRows[1]
        recipient.lines = savedRows[2]
        tabs.close(recipient)
        await WorkGroupBoards.flush()
        precondition(work.links[recipient.route] == nil && work.links[peer.route] != nil)
        do {
            _ = try await recipient.node.call("doc.read", ["doc": owned])
            preconditionFailure("stale access after leaving group")
        } catch JarvisNode.Failure.service(let reason) { precondition(reason.contains("forbidden")) }
        print("PASS transitive groups, rename, UUID board merge, ACL removal, agent queue handoff, request replay, cycle guard, snapshot metadata")
        let initial = work.latest!
        let restored = try JSONDecoder().decode(WorkJournal.self, from: JSONEncoder().encode(initial))
        precondition(restored == initial)
        peer.unlink(ID)
        precondition(peer.links.isEmpty && work.links.isEmpty)
        tabs.close(peer)
        for provider in [WorkAgent.claude, .antigravity] {
            work.update(agent: provider, directory: area)
            precondition(
                work.submit(provider == .claude ? "IMAGE_CLAUDE" : "IMAGE_AGY", english: false, attachments: [pic]))
            for _ in 0..<300 where work.active { try await Task.sleep(for: .milliseconds(20)) }
            precondition(
                work.lines.last?.text == (provider == .claude ? "CLAUDE_RESULT" : "AGY_RESULT"),
                work.error ?? "wrong stream result")
        }
        for provider in [WorkAgent.claude,.antigravity] {
            let channel=WorkSession()
            channel.update(agent:provider,directory:area)
            precondition(channel.submit("PROVIDER_FORM_TEST",english:true))
            let inbox=AgentQuestions.shared
            for expected in (provider == .claude ? ["PDF"+AgentQuestion.separator+"Text"]:["Document","Custom"]) {
                for _ in 0..<400 where inbox.queue.isEmpty && channel.active {try await Task.sleep(for:.milliseconds(15))}
                guard let form=inbox.queue.first,let q=form.questions.first,form.provider==provider else{preconditionFailure(channel.error ?? "Missing provider form")}
                inbox.update(form.id,q.id,expected)
                await inbox.submit(form.id)
            }
            for _ in 0..<400 where channel.active {try await Task.sleep(for:.milliseconds(15))}
            precondition(!channel.active && channel.error==nil && inbox.queue.isEmpty)
            precondition(channel.catalog.contains{$0.id=="provider-fixture"})
            let last=channel.lines.last!.id
            channel.lines.append(WorkLine(mine:true,text:"future text"))
            channel.forkAt(last)
            precondition(tabs.current.lines.last?.id==last && tabs.current.address != channel.address)
            tabs.close(tabs.current)
        }
        print("PASS Claude multi-answer, ACP choice and write-in, command catalogs, reject non-question permissions, point-in-time forks")
        work.update(agent: .codex, directory: area)
        precondition(work.route == ID && work.latest == initial && work.options == prefs)
        let route = WorkRoute(environment: "a", session: "orca_session_id:fake")
        let remote = WorkRoute(environment: "b", session: route.session)
        precondition(route != remote && route.id != remote.id)
        let token = try WorkDelivery.accepted(
            ["status": "accepted", "receipt": ["requestId": "t1", "orcaSessionId": "fake"]], route)
        let still = try token.checked([
            "requestId": "t1", "orcaSessionId": "fake", "status": "timed_out", "stage": "queued",
        ])
        let done = try still.checked([
            "requestId": "t1", "orcaSessionId": "fake", "status": "done", "outcome": "success", "turn": "shared",
        ])
        precondition(!token.success && still.waiting && done.success && done.route == route)
        do {
            _ = try token.checked([
                "status": "done", "outcome": "success", "requestId": "t1", "orcaSessionId": "other",
            ])
            preconditionFailure("wrong recipient")
        } catch {}
        do {
            _ = try token.checked([
                "status": "done", "outcome": "success", "requestId": "wrong", "orcaSessionId": "fake",
            ])
            preconditionFailure()
        } catch {}
        var cl = WorkJournal("Claude")
        cl.ingest([
            "type": "assistant",
            "message": [
                "content": [
                    ["type": "tool_use", "id": "runner", "name": "Agent", "input": ["description": "Design review"]]
                        as WorkBridge.Dict
                ]
            ],
        ])
        cl.ingest(["type": "system", "subtype": "task_started", "tool_use_id": "runner", "task_id": "sub"])
        cl.ingest([
            "type": "assistant", "parent_tool_use_id": "runner",
            "message": ["content": [["type": "text", "text": "checking"]]],
        ])
        cl.ingest([
            "type": "system", "subtype": "task_notification", "task_id": "sub", "status": "completed",
            "summary": "done",
        ])
        precondition(cl.children.count == 1 && cl.children[0].result == "done" && cl.children[0].phase == .done)
        print(
            "PASS native clipboard, three provider image transports, sibling invalidation, dynamic peer lookup, nested results, receipts, scope, source identity"
        )
        work.reset()
        work.options = .standard(.codex)
        let repo = area.appendingPathComponent("Studio", isDirectory: true)
        try fm.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try "ref: refs/heads/feature/gallery".write(
            to: repo.appendingPathComponent(".git/HEAD"), atomically: true, encoding: .utf8)
        work.update(agent: .codex, directory: repo)
        work.access = .workspace
        work.account = WorkAccount(
            signedIn: true, limits: [WorkLimit(id: "primary", remaining: 0.74, minutes: 300, reset: nil)])
        let sample = WorkLine(mine: true, text: "请并行检查展览页面的布局和文案，整理发布前的修改清单。")
        work.lines = [sample]
        var journal = WorkJournal("Codex", task: sample.text, model: "GPT-6.3-Astra")
        journal.identify("fixture")
        for (index, title) in ["布局检查", "文案核对", "发布验收"].enumerated() {
            let key = "worker-\(index)"
            let j = journal.locate(key, owner: "fixture")
            journal.members[j].name = title
            journal.members[j].model = "GPT-6.3-Astra"
            journal.members[j].task = ["检查移动端与桌面端的页面布局。", "核对活动说明的日期、地点和开放时间。", "汇总两份检查结果并生成发布清单。"][index]
            journal.members[j].record("Files", "Sources/Gallery.swift")
            journal.members[j].record("Shell", "swift test --filter GalleryLayout\nExecuted 8 tests, with 0 failures")
            journal.members[j].result = ["已验证 3 种窗口宽度，建议缩短窄屏副标题。", "发现一处闭馆日期不一致。", "已整理为两项修改，等待确认。"][index]
            journal.members[j].mark(.done)
        }
        journal.finish(.done)
        journal.tokens = 8420
        work.journals[sample.id] = journal
        work.lines.append(
            WorkLine(mine: false, text: "### 发布前确认\n\n- **页面布局**　缩短窄屏副标题，避免遮住展览日期。\n- **活动说明**　核对周一的闭馆时间，再同步到预约页。"))
        let url = repo.appendingPathComponent("Gallery.swift")
        try "// sample".write(to: url, atomically: true, encoding: .utf8)
        work.attach([url, pic])
        for en in [false, true] {
            app.english = en
            let width: CGFloat = en ? 698 : 902
            try await render(
                WorkView().padding(14).frame(width: width, height: 698), size: .init(width: width, height: 698),
                name: en ? "work-dark" : "work", english: en)
        }
        precondition(JarvisLanguage.usesEnglish(nil, preferred: ["en-GB"]))
        precondition(JarvisLanguage.usesEnglish("en", preferred: ["zh-Hans"]))
        precondition(!JarvisLanguage.usesEnglish(nil, preferred: ["zh-Hans-CN"]))
        let fixture = DreamEvidence(ref:"test",source:"jarvis",date:.now,title:"用户操作 · 修改项目",text:"Test · 标题 · 重要程度",mine:true)
        precondition(fixture.displayTitle(true) == "You · Updated project" && fixture.displayDetail(true) == "Test · Title · Priority")
        precondition(fixture.displayTitle(false) == fixture.title && fixture.displayDetail(false) == fixture.text)
        precondition(ConnectorImport.sample(english:true).range(of:"[一-龥]",options:.regularExpression) == nil)
        for provider in WorkAgent.allCases {
            for item in ChatCommand.palette(home:false,agent:provider) {
                precondition((item.en + item.title(true)).range(of:"[一-龥]",options:.regularExpression) == nil)
            }
        }
        for item in ConnectorInfo.catalog {
            precondition((item.title(true) + item.scope(true)).range(of:"[一-龥]",options:.regularExpression) == nil)
        }
        print("PASS English system fallback, language switch, activity metadata, connector template, names, scopes and command hints")
        let liveTab = WorkTabs.shared.current
        liveTab.surface = .desktop
        liveTab.desktop.agent = nil
        let originalDraft = app.workDraft
        for en in [false,true] {
            app.english = en
            let width: CGFloat = en ? 698 : 902
            try await render(
                WorkView().padding(14).frame(width:width,height:650),size:.init(width:width,height:650),
                name: en ? "desktop-en" : "desktop-zh",english:en)
        }
        await liveTab.desktop.reload()
        let mode = liveTab.desktop
        precondition(mode.targets.count == 3 && mode.target == nil && !mode.canSend)
        mode.selected = mode.targets[0].id
        mode.draft = "Private to tab one"
        precondition(mode.canSend)
        mode.selected = mode.targets[1].id
        precondition(mode.draft.isEmpty && !mode.canSend && mode.otherDrafts.count == 1)
        mode.draft = String(repeating: "x", count: 30001)
        precondition(!mode.canSend)
        mode.drafts = [:]
        mode.leave()
        precondition(liveTab.desktop.pending == nil && originalDraft == app.workDraft)
        liveTab.surface = .cli
        precondition(liveTab.cli)
        liveTab.surface = .chat
        precondition(!liveTab.cli)
        print("PASS Chat, CLI, Desktop surfaces and original draft retained")
        for en in [false, true] {
            app.english = en
            try await render(
                SharedWorkspacePanel(work: work), size: .init(width: 820, height: 605),
                name: en ? "workspace-en" : "workspace", english: en)
            try await render(
                NativeTargetPicker(), size: .init(width: 540, height: 410),
                name: en ? "native-en" : "native", english: en)
        }
        app.english = false
        let host = WorkSession(defaults: autoPrefs)
        host.update(agent: .codex, directory: area)
        host.memoryApp = app
        let responder = WorkSession(defaults: autoPrefs) { question, _, _, _, _ in
            if question.contains("only-this-file-marker") {
                precondition(!question.contains("Prior conversation") && question.contains("file-task"))
                return "verified file and task"
            }
            precondition(question == "synthetic check")
            return "verified worker completion"
        }
        responder.update(agent: .codex, directory: area)
        responder.memoryApp = app
        try await host.startSharing("")
        let mapping = try await host.node.call(
            "session.bind",
            [
                "provider": "orca", "environment": "QA", "native": "orca_session_id:demo", "kind": "chat",
                "generation": "v1",
            ], host: true)
        precondition(
            mapping["jarvisID"] as? String == WorkRoute(environment: "QA", session: "orca_session_id:demo").id)
        try await responder.startSharing("")
        let origin = host.node
        let member = responder.node.actorID
        let worker1 = WorkSession(defaults: autoPrefs)
        let worker2 = WorkSession(defaults: autoPrefs)
        let group = UUID()
        func launch(_ scope: WorkMemoryScope) -> WorkLaunch {
            .init(
                id: UUID(), parent: group, chat: chat.id, profile: WorkLaunch.profileID(app.home), question: UUID(),
                round: 1, request: nil, signature: "fixture", provider: "codex", directory: area, level: "restricted",
                text: "Test", memoryScope: scope)
        }
        let sharedID = try await worker1.prepareCollaboration(launch(.standard))
        let otherID = try await worker2.prepareCollaboration(launch(.standard))
        precondition(sharedID == otherID)
        let isolated = WorkSession(defaults: autoPrefs)
        isolated.changeMemory(.init(mode: .off))
        let isolatedID = try await isolated.prepareCollaboration(launch(.init(mode: .off)))
        precondition(sharedID != isolatedID)
        do {
            _ = try await isolated.node.call("doc.read", ["doc": sharedID])
            preconditionFailure("Access across distinct scopes")
        } catch JarvisNode.Failure.service(let reason) { precondition(reason.contains("forbidden")) }
        print("PASS shared Home task group by grant, no cross-scope access")
        let shared = try await origin.call("doc.create", ["title": "发布前检查", "members": [member]], host: true)
        let testDoc = shared["id"] as! String
        _ = try await origin.call(
            "doc.update", ["doc": testDoc, "section": "交付范围", "body": "**展览预约** · 检查窄屏和深色外观。"], host: true)
        _ = try await responder.node.call(
            "doc.update", ["doc": testDoc, "section": "检查结果", "body": "已验证 3 种窗口宽度。建议缩短窄屏副标题。"], host: true)
        let updates = await host.unreadSummary()
        precondition(updates.contains(testDoc) && host.documentUnread == 1 && !host.active && host.lines.isEmpty)
        let human = try await origin.call("doc.read", ["doc": testDoc, "reader": "person", "after": 0], host: true)
        _ = try await origin.call(
            "doc.ack", ["doc": testDoc, "reader": "person", "through": human["through"]!], host: true)
        let waiting = await host.unreadSummary()
        precondition(host.documentUnread == 0 && host.agentUnread == 1 && waiting.contains(testDoc))
        let agentPage = try await origin.call("doc.read", ["doc": testDoc, "after": 0])
        _ = try await origin.call("doc.ack", ["doc": testDoc, "through": agentPage["through"]!])
        let reviewed = await host.unreadSummary()
        precondition(host.agentUnread == 0 && reviewed.isEmpty && host.documentUnread == 0)
        print("PASS user acknowledgment does not consume an agent revision")
        let additional = try await responder.node.call(
            "doc.update", ["doc": testDoc, "section": "检查结果", "base":agentPage["through"]!, "body": "检查追加内容。"], host: true)
        precondition(additional["status"] as? String == "saved")
        _ = await host.unreadSummary()
        precondition(host.documentUnread == 1 && host.agentUnread == 1)
        let aiFirst = try await origin.call("doc.read", ["doc":testDoc, "after":0])
        _ = try await origin.call("doc.ack", ["doc": testDoc, "through": aiFirst["through"]!])
        _ = await host.unreadSummary()
        precondition(host.documentUnread == 0 && host.agentUnread == 0)
        let remaining = try await origin.call("doc.list", host:true)["items"] as! [JarvisNode.Object]
        precondition(remaining.contains { $0["id"] as? String == testDoc && $0["userUnread"] as? Int == 1 })
        print("PASS AI acknowledgment clears visible badge while retaining the personal read position")
        let channel = try await origin.call("run.create", ["objective": "检查布局", "members": [member]], host: true)
        let run = channel["id"] as! String
        let task = try await origin.call("task.create", ["run": run, "spec": "synthetic check"])
        let dispatched = try await origin.call("worker.start", ["run": run, "task": task["id"]!, "to": member])
        let records = try await responder.node.call("inbox")["items"] as! [[String: Any]]
        precondition(records.count == 1 && records[0]["dispatch"] as? String == dispatched["id"] as? String)
        try await responder.receiveDispatch(records[0])
        var received = false
        for _ in 0..<30 {
            let latest = try await origin.call("worker.show", ["run": run, "dispatch": dispatched["id"]!])
            if latest["state"] as? String == "completed" {
                precondition(latest["output"] as? String == "verified worker completion")
                received = true
                break
            }
            try await Task.sleep(for: .milliseconds(120))
        }
        precondition(received)
        let qa = try await origin.call("task.create", ["run": run, "spec": "Synthetic decision"])
        let wd = try await origin.call("worker.start", ["run": run, "task": qa["id"]!, "to": member])
        let scope = ["run": run, "dispatch": wd["id"] as! String]
        _ = try await responder.node.call("worker.accept", scope)
        var priorQuestion: WorkerQuestion?
        for allow in [true, false] {
            let ask = scope.merging(["question": "是否对测试资料进行一次只读检查？"]) { _, new in new }
            let wait = try await responder.node.call("worker.prompt", ask)
            let questions = try await WorkerQuestion.pending(origin, run: run)
            guard questions.count == 1, let question = questions.first,
                  question.id == wait["prompt"] as? String else { fatalError("no owner prompt") }
            if let priorQuestion {
                precondition(question.id != priorQuestion.id)
                try await priorQuestion.decide(allow: true)
                let stillWaiting = try await WorkerQuestion.pending(origin, run: run)
                precondition(stillWaiting == questions)
            }
            try await render(WorkerDecisionCard(question: question, english: !allow) { _ in }.padding(8).frame(width: 730, height: 128),
                size: .init(width: 730, height: 128), name: allow ? "approval" : "denial", english: !allow)
            try await question.decide(allow: allow)
            let reply = try await responder.node.call("worker.show", scope)
            precondition(reply["decision"] as? String == (allow ? "approve" : "deny") && reply["state"] as? String == "running")
            let pending = try await WorkerQuestion.pending(origin, run: run)
            precondition(pending.isEmpty)
            priorQuestion = question
        }
        _ = try await responder.node.call("worker.done", scope.merging(["status":"completed","result":"QA"]) { _, new in new })
        print("PASS owner-only approval card, one-time allow, replay isolation, denial and worker readback")
        let source = area.appendingPathComponent("Checklist.txt")
        let copy = area.appendingPathComponent("Delivery.txt")
        let originalData = Data(repeating: 88, count: 318777)
        try originalData.write(to: source)
        let published = try await origin.publish(source, doc: testDoc)
        try await responder.node.download(doc: testDoc, file: published["section"] as! String, to: copy)
        let verifyBytes = try Data(contentsOf: copy)
        precondition(verifyBytes == originalData)
        let attached = area.appendingPathComponent("brief.txt")
        try Data("only-this-file-marker".utf8).write(to: attached)
        let fileID = try await origin.publish(attached, doc: testDoc)["section"] as! String
        let pair = NativeDestinations.Paired(node: origin, run: run, recipient: member)
        NativeDestinations.shared.bind(origin, run: run, recipient: member, title: "QA", provider: .codex)
        let fresh = ChatLog(entries: [Entry(user: true, text: "Test", scope: HomeAccess.full.rawValue)])
        let other = ChatLog(entries: [Entry(user: true, text: "Unrelated", scope: HomeAccess.full.rawValue)])
        app.homeAccess = .full
        app.desk.chats = [fresh, other]
        app.pending = fresh.id
        let chain = WorkChain(chat: fresh.id, question: fresh.entries[0].id, app: app, session: host)
        let invocation = try chain.invoke(
            "work_send",
            arguments: [
                "target_id": pair.alias, "task": "file-task", "memory_scope": "combined", "request_id": "qa",
                "attachment_ids": [fileID],
            ], app: app)
        guard let runKey = invocation["id"] as? String else { fatalError("failed to start \(invocation)") }
        var delivered: JarvisNode.Object?
        for _ in 0..<40 {
            let search = try await responder.node.call("worker.next", ["from": origin.actorID])
            if let row = (search["items"] as? [JarvisNode.Object])?.first {
                delivered = row
                break
            }
            try await Task.sleep(for: .milliseconds(150))
        }
        guard let row = delivered else { fatalError("No incoming work") }
        var forged = row
        forged["text"] = "wrong task"
        do {
            try await responder.receiveDispatch(forged)
            preconditionFailure("modified task executed")
        } catch JarvisNode.Failure.service(let reason) { precondition(reason == "dispatch_mismatch") }
        try await responder.receiveDispatch(row)
        let reports = try await chain.collect()
        precondition(
            reports?.contains("verified file and task") == true
                && chain.deliveredTickets.map(\.uuidString) == [runKey])
        let proof = try await origin.call("worker.show", ["run": run, "dispatch": row["dispatch"]!])
        precondition(proof["effective_scope"] as? String == "work")
        app.pending = nil
        let unconfirmed = WorkHandoff.saved(app.home)
        precondition(unconfirmed.count == 1)
        let reloadedApp = JarvisStore(dataFolder: app.home)
        reloadedApp.chatID = other.id
        reloadedApp.homeAccess = .selected
        await WorkRecovery.shared.poll(reloadedApp, session: host)
        precondition(reloadedApp.desk.chats[0].entries.count == 1)
        reloadedApp.homeAccess = .full
        await WorkRecovery.shared.poll(reloadedApp, session: host)
        precondition(reloadedApp.desk.chats[0].entries.last?.text.contains("verified file and task") == true)
        try unconfirmed[0].store(app.home)
        let again = JarvisStore(dataFolder: app.home)
        again.homeAccess = .full
        await WorkRecovery.shared.poll(again, session: host)
        precondition(
            again.desk.chats[0].entries.count == 2 && again.desk.chats[1].entries.count == 1
                && WorkHandoff.saved(app.home).isEmpty)
        print(
            "PASS paired Home dispatch, grant ceiling, tampered envelope rejection, actual attachment via prompt and single callback to original chat after reload"
        )
        try await render(
            SharedWorkspacePanel(work: host), size: .init(width: 820, height: 605), name: "workspace-live",
            english: false)
        precondition(unconfirmed[0].authorized(autoPrefs))
        NativeDestinations.shared.forget(pair.alias)
        NativeDestinations.shared.bind(origin, run: run, recipient: member, title: "Reconnected", provider: .codex)
        precondition(!unconfirmed[0].authorized(autoPrefs))
        print("PASS reconnecting an identical target cannot revive an old callback grant")
        let exchange = SharedDirectory.shared
        try await exchange.share(origin, doc: testDoc, in: area, reveal: false)
        try await exchange.share(origin, doc: testDoc, in: area, reveal: false)
        let channels = exchange.records(origin, doc: testDoc)
        precondition(channels.count == 2 && channels[0].id != channels[1].id)
        let readyName = UUID().uuidString + ".ready"
        for (n, channel) in channels.enumerated() {
            let markdown = try String(
                contentsOf: channel.folder.appendingPathComponent("Workspace.md"), encoding: .utf8)
            precondition(!markdown.contains("Checklist.txt") && !markdown.contains("brief.txt"))
            let outbox = channel.folder.appendingPathComponent("Updates")
            let file = outbox.appendingPathComponent(readyName)
            let body = Data("isolated-exchange-\(n)".utf8)
            try body.write(to: file, options: .atomic)
            try fm.createSymbolicLink(
                at: outbox.appendingPathComponent(UUID().uuidString + ".ready"), withDestinationURL: attached)
            await exchange.refresh(channel)
            precondition(fm.fileExists(atPath: file.appendingPathExtension("received").path))
            try body.write(to: file, options: .atomic)
            await exchange.refresh(channel)
            precondition(exchange.failures[channel.id] == nil)
        }
        let changes = try await origin.call("doc.read", ["doc": testDoc, "after": 0])["changes"] as! [[String: Any]]
        let incoming = changes.filter { ($0["author"] as? String)?.hasPrefix("external:") == true }
        precondition(incoming.count == 2 && Set(incoming.compactMap { $0["author"] as? String }).count == 2)
        precondition(!changes.contains(where: { $0["body"] as? String == "only-this-file-marker" }))
        exchange.stop(channels[0].id)
        precondition(exchange.records(origin, doc: testDoc).count == 1)
        exchange.stopAll(origin)
        print(
            "PASS two external folders, isolated authorship, exact replay, symlink rejection and independent disconnect"
        )
        try await responder.stopSharing()
        print("PASS Swift/SQLite end-to-end, shared doc, no wake, receiver, task proof, file digest and revocation.")
        app.section = .jarvis
        app.mode = .dream
        try await render(
            TopBar().padding(10).frame(width: 890, height: 74), size: .init(width: 890, height: 74), name: "home-bar",
            english: false)
        work.removeFiles()
        work.active = true
        app.workDraft = "请再检查一下移动端的导航。"
        precondition(work.enqueue("请统一海报与预约页中的日期。", english: false))
        try await render(
            WorkView().padding(10).frame(width: 710, height: 600), size: .init(width: 710, height: 600),
            name: "queue", english: false)
        work.active = false
        if let first = work.followUps.first { work.discardCard(first) }
        try await render(
            WorkRunPanel(journal: journal, initial: "worker-0", en: false, driver: nil),
            size: .init(width: 786, height: 530), name: "team", english: false)
        print(
            "PASS: 6 synthetic Work task views, two languages and appearances, narrow editor, active and finished task, draft preserved."
        )
    }
}
