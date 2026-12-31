import AppKit
import SwiftUI

// Offscreen tests use an isolated home, synthetic data and mock processes only.
@main @MainActor enum ChatStreamChecks {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.appearance = NSAppearance(named: .darkAqua)
        Task { @MainActor in
            do {
                try await run()
                exit(0)
            } catch {
                print("FAIL", error)
                exit(1)
            }
        }
        app.run()
    }
    enum Check: Error { case failed(String) }
    static func check(_ ok: Bool, _ title: String) throws {
        guard ok else { throw Check.failed(title) }
        print("PASS", title)
        fflush(stdout)
    }
    static func wait(_ ms: Int = 140) async throws { try await Task.sleep(for: .milliseconds(ms)) }
    static func agyLaunchChecks() throws {
        let rpc = WorkRPC(agent: .antigravity, options: .standard(.antigravity), prompt: "public fixture")
        rpc.accept(["id": 2, "result": ["sessionId": "parent"]])
        func update(_ event: WorkBridge.Dict) {
            rpc.accept(["method": "session/update", "params": ["sessionId": "parent", "update": event]])
        }
        let launch: WorkBridge.Dict = [
            "sessionUpdate": "tool_call", "toolCallId": "spawn", "title": "Run invoke_subagent",
            "rawInput": ["Role": "Reviewer", "TypeName": "Research", "Prompt": "Inspect layout\napi_key=redactme"]
        ]
        update(launch)
        update(launch)
        update(["sessionUpdate": "tool_call_update", "toolCallId": "spawn", "status": "completed"])
        var children = rpc.snapshot.children
        let initialSelection = children.first?.id ?? ""
        try check(children.count == 1 && children[0].name == "Reviewer" && children[0].phase == .running
                  && children[0].task.contains("Inspect layout") && !children[0].task.contains("redactme"),
                  "agy ACP launch is idempotent, redacted and remains open after tool completion")
        update(["sessionUpdate":"tool_call","parentToolCallId":"spawn","toolCallId":"trace","title":"Read"])
        update(["sessionUpdate":"agent_message_chunk","_meta":["antigravity":["subagentId":"real"]],
                "content":["text":"child response"]])
        update(["sessionUpdate":"tool_call_update","toolCallId":"spawn","status":"completed",
                "_meta":["antigravity":["childAgentId":"real"]]])
        update(["sessionUpdate":"tool_call_update","toolCallId":"trace","parentToolCallId":"spawn","status":"completed"])
        children = rpc.snapshot.children
        try check(children.count == 1 && children[0].id == "real" && children[0].parent == "parent"
                  && children[0].entries.count == 2 && children[0].entries.first?.phase == .done
                  && children[0].name == "Reviewer" && children[0].phase == .running && rpc.preview.isEmpty
                  && rpc.snapshot.memberID(initialSelection) == "real",
                  "agy ACP merges early and late child activity without polluting the parent")
        update(["sessionUpdate":"tool_call","toolCallId":"b","name":"invoke_subagent","rawInput":
                ["Subagents": #"[{"Role":"Survey","Prompt":"First"},{"TypeName":"Edit","Prompt":"Second"}]"#]])
        update(["sessionUpdate":"tool_call_update","toolCallId":"b","status":"failed"])
        var restored = try JSONDecoder().decode(WorkJournal.self, from: JSONEncoder().encode(rpc.snapshot))
        restored.finish(.done)
        try check(restored.children.map(\.phase) == [.unknown, .failed, .failed]
                  && restored.children.map(\.name) == ["Reviewer", "Survey", "Edit"],
                  "agy ACP batch, failed launch and unresolved worker status survive persistence")
    }
    static func capture(_ w: NSWindow, _ url: URL) throws {
        guard let v = w.contentView else { throw Check.failed("window") }
        v.layoutSubtreeIfNeeded()
        let box = v.bounds
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(box.width) * 2, pixelsHigh: Int(box.height) * 2, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
            bitsPerPixel: 0)!
        rep.size = box.size
        w.effectiveAppearance.performAsCurrentDrawingAppearance { v.cacheDisplay(in: box, to: rep) }
        try rep.representation(using: .png, properties: [:])!.write(to: url)
    }

    static func readers(_ view: NSView) -> [NSTextView] {
        if let text = view as? NSTextView, !text.isEditable, text.isSelectable { return [text] }
        return view.subviews.flatMap { readers($0) }
    }

    // A correct scroll offset and viewport rectangle can still leave all
    // characters above the last code block unpainted until the first scroll.
    static func checkInitialReply(in window: NSWindow) async throws {
        let line = "这是一条用于测量对话区域排版和页面滚动开销的示例回复。**这段话有粗体**，some text in English 和中文混排。"
        let group = "### 示例标题\n\n" + String(repeating: line, count: 3) + "\n\n- 简单列表一\n- 简单列表二\n\n"
        let code = "~~~text\n" + String(repeating: "│    目录 子目录\n", count: 8) + "~~~\n\n"
        let source = String(repeating: group, count: 6) + code + line + "\n\n" + line + "\n\n结束。"
        let host = NSHostingView(rootView: ScrollViewReader { proxy in
            DeskScrollView {
                VStack(spacing: 22) {
                    RichReply(blocks: WorkMarkdown(source).blocks, english: false, points: 14)
                    Color.clear.frame(height: 58).id("end")
                }.padding(14).frame(width: 760).environment(\.chatFontSize, 14)
            }
            .modifier(WorkScrollFollow(proxy: proxy, target: "end", revision: 1, en: false))
        })
        host.sizingOptions = []
        window.setContentSize(NSSize(width: 760, height: 570))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await wait(180)
        host.layoutSubtreeIfNeeded()
        guard let text = readers(host).first(where: { $0.string.contains("示例标题") }), let manager = text.textLayoutManager,
              let range = manager.textViewportLayoutController.viewportRange,
              let first = manager.textLayoutFragment(for: range.location) else {
            throw Check.failed("missing initial text viewport")
        }
        let visible = text.bounds.intersection(text.visibleRect)
        try check(visible.minY > 0 && first.layoutFragmentFrame.minY <= visible.minY + 24,
                  "initial viewport includes the prose above the code block without scrolling")
    }

    static func checkReply(in window: NSWindow) throws {
        guard let view = window.contentView else { throw Check.failed("missing reply") }
        let texts = readers(view)
        let bodies = texts.filter { $0.identifier?.rawValue != "chat.attachment" && !($0 is ReplyTableTextView) }
        guard bodies.count == 1, let text = bodies.first, let manager = text.textLayoutManager else {
            throw Check.failed("expected one TextKit 2 reader for the mixed reply")
        }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let tables = texts.compactMap { $0 as? ReplyTableTextView }
        guard tables.count == 1, let table = tables.first else {
            throw Check.failed("expected one selectable surface for all rows")
        }
        let rows = (table.string as NSString).range(of: "标题\n4\n表格\n2")
        try check(rows.location != NSNotFound, "both data rows are in the same text storage")
        table.setSelectedRange(rows)
        try check(table.writeSelection(to: board, types: table.writablePasteboardTypes)
                  && board.string(forType: .string) == "标题\t4\n表格\t2", "selected cells copy as tab-separated rows")
        board.clearContents()
        text.selectAll(nil)
        try check(text.writeSelection(to: board, types: text.writablePasteboardTypes)
                  && text.textLayoutManager === manager, "native selection keeps the TextKit 2 stack")
        let copy = board.string(forType: .string) ?? ""
        try check(copy.hasPrefix("验收结果") && copy.contains("首页")
                  && copy.contains("标题\t4\n表格\t2") && copy.contains("print('边生成边显示')")
                  && copy.hasSuffix("补充说明，正在核对 清单。") && !copy.contains("\u{FFFC}"),
                  "selection includes list, table, code and trailing prose")
    }

    static func transcriptLineHeights() throws {
        let fits = DeskFontFamily.allCases.allSatisfy { chinese in
            DeskFontFamily.allCases.allSatisfy { english in
                let faces = DeskTypeface(chinese: chinese, english: english)
                return ChatTypography.sizes.allSatisfy { size in
                    let points = CGFloat(size)
                    let options = TextOptions(points: points, typeface: faces, font: .system(size: points),
                                              limit: 5, alignment: .leading, supportsFiles: false)
                    let style = options.paragraph(points)
                    let standard = (points * 1.3 * 2).rounded() / 2
                    let required = faces == DeskTypeface() ? standard :
                        max(standard, faces.minimumLineHeight(for: .systemFont(ofSize: points)))
                    return style.minimumLineHeight == required && style.maximumLineHeight >= required &&
                        style.lineSpacing >= 0 && required + style.lineSpacing == points * ChatTypography.leading
                }
            }
        }
        try check(fits, "native chat fits both typefaces without exceeding the five-line fold budget")
    }

    static func run() async throws {
        try transcriptLineHeights()
        try await ReaderChecks.run()
        try agyLaunchChecks()
        let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let folder = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true).resolvingSymlinksInPath()
        let home = folder.appendingPathComponent("desktop")
        let app = JarvisStore(dataFolder: home)
        let memory = MemoryStore(folder: folder.appendingPathComponent("memory"))
        app.english = false
        app.assistantLibrary = memory
        app.account = WorkAccount(signedIn: true)
        app.homeAccess = .selected
        app.chatInput.folder = folder
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 832, height: 660), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        func show(_ name: String) {
            let v = NSHostingView(
                rootView: Group {
                    if name == "home" {
                        Conversation().padding(.horizontal, 28).padding(.top, 66).padding(.bottom, 20)
                    } else if name == "memory" {
                        MemoryChat().padding(22)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(nsColor: .windowBackgroundColor))
                    .environmentObject(app).environmentObject(memory).environment(\.colorScheme, .dark).environment(
                        \.locale, app.locale))
            window.contentView = v
            window.setContentSize(NSSize(width: 832, height: 660))
        }
        var parser = StreamingMarkdown()
        let heading = "## 验收结果\n\n"
        let list = "- **首页** 已验证\n- Work 已验证\n\n"
        let table = "| 项目 | 数量 |\n|---|---:|\n| 标题 | 4 |\n| 表格 | 2 |\n"
        let prefix = heading + list + table + "\n"
        parser.update(heading + "正在核对 **重要")
        try check(
            parser.authored.hasSuffix("**重要") && StreamingMarkdown.display("正在核对 **重要") == "正在核对 **重要**",
            "unfinished strong repaired only for display")
        parser.update(prefix)
        let first = parser.blocks
        try check(
            first.count == 4 && first[1].nest.marker == .bullet, "heading, list and table are parsed during stream")
        if case .table(let value) = first[3].content {
            try check(value.rows.count == 3, "table rows before final event")
        } else {
            throw Check.failed("missing live table")
        }
        let fence = String(repeating: "\u{60}", count: 3)
        let growing = prefix + fence + "swift\nlet result = 42\n\nprint(result)"
        parser.update(growing)
        try check(
            parser.reused >= 2 && Array(parser.blocks.prefix(4)) == first, "stable prefix reused while code grows")
        guard case .snippet(let code) = parser.blocks.last?.content else { throw Check.failed("fence") }
        try check(
            !code.closed && code.code.contains("print(result)"), "unterminated fence renders as code with blank lines"
        )
        let full = growing + "\n" + fence + "\n\n> 结束\n"
        parser.update(full)
        try check(parser.blocks == WorkMarkdown(full).blocks, "completed rich blocks match final document")
        let longTable = table + (0..<24).map { "| 行 \($0) | \($0) |\n" }.joined()
        parser.update(longTable)
        parser.update(longTable + "| 总结 | 10 |")
        try check(
            parser.streamedRows > 20 && parser.blocks == WorkMarkdown(parser.authored).blocks,
            "append rows with stable header and settled cells")
        parser.update("## 修订\n\n链接 [检查](https://example")
        try check(
            parser.reused == 0 && parser.blocks.count == 2
                && StreamingMarkdown.display("[检查](https://example") == "检查", "replacement and pending destination")
        parser.update("**e\u{301}** 👩🏽‍💻\n\n### 小节\n\n~~更新~~")
        try check(parser.blocks == WorkMarkdown(parser.authored).blocks, "unicode and replaced content")
        let incomplete = fence + "html\n<div>稍候</div>"
        parser.update(incomplete)
        guard case .snippet(let html) = parser.blocks.last?.content else { throw Check.failed("live html") }
        try check(!html.supportsPreview, "partial HTML cannot preview")
        var checkStream = StreamingMarkdown()
        let chunks = [
            heading, list, table, "\n" + fence + "python\n", "print('边生成边显示')\n", fence + "\n\n", "补充说明，正在核对 **清单",
            "**。",
        ]
        var input = ""
        for part in chunks {
            for char in part {
                input.append(char)
                checkStream.update(input)
            }
        }
        try check(
            checkStream.blocks == WorkMarkdown(input).blocks && checkStream.authored == input,
            "character deltas do not duplicate content")
        let richWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 664, height: 508), styleMask: [.borderless], backing: .buffered,
            defer: false)
        richWindow.isReleasedWhenClosed = false
        richWindow.contentView = NSHostingView(
            rootView: StreamText(text: input).modifier(ChatTypography()).padding(24).frame(
                maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading
            ).background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .dark))
        richWindow.setContentSize(.init(width: 664, height: 508))
        try await wait(320)
        try capture(richWindow, out.appendingPathComponent("rich-live.png"))
        try checkReply(in: richWindow)
        richWindow.contentView = NSHostingView(
            rootView: WorkReply(source: input, english: false).modifier(ChatTypography()).padding(24))
        try await wait(180)
        richWindow.contentView?.layoutSubtreeIfNeeded()
        try checkReply(in: richWindow)
        try await checkInitialReply(in: richWindow)
        richWindow.close()

        let stream = ChatStream()
        stream.claude(["type": "stream_event", "event": ["type": "message_start", "message": ["id": "r"]]])
        func piece(_ text: String, _ kind: String = "text_delta", _ child: String? = nil) {
            var item: WorkBridge.Dict = [
                "type": "stream_event",
                "event": ["type": "content_block_delta", "index": 1, "delta": ["type": kind, "text": text]]
                    as WorkBridge.Dict,
            ]
            if let child { item["parent_tool_use_id"] = child }
            stream.claude(item)
        }
        piece("一")
        piece("hidden", "thinking_delta")
        piece("child", "text_delta", "other")
        piece("二")
        try check(stream.snapshot.text == "一二", "Claude partial text, hidden block and child isolation")
        let acp = ChatStream()
        acp.acp(["sessionUpdate": "agent_thought_chunk", "content": ["text": "hidden"]])
        acp.acp(["sessionUpdate": "agent_message_chunk", "content": ["text": "公开回复"]])
        try check(
            acp.snapshot.text == "公开回复" && acp.snapshot.activity.steps.isEmpty, "Antigravity visible content only")
        acp.acp(["sessionUpdate":"tool_call","toolCallId":"a","title":"Read"])
        acp.acp(["sessionUpdate":"agent_message_chunk","content":["text":"最终结果"]])
        acp.acp(["sessionUpdate":"tool_call_update","toolCallId":"a","status":"completed"])
        try check(acp.snapshot.text=="最终结果" && acp.snapshot.activity.steps.map(\.kind)==[.update,.tool],"ACP tool boundaries retain the earlier update")
        let nativeImage=ChatStream()
        nativeImage.codex("item/started",["item":["type":"imageGeneration","id":"art","status":"generating"]])
        nativeImage.codex("item/completed",["item":["type":"imageGeneration","id":"art","status":"completed","savedPath":"result.png"]])
        let savedImage=try JSONDecoder().decode(ChatActivity.self,from:JSONEncoder().encode(nativeImage.snapshot.activity))
        try check(savedImage.ended==nil && savedImage.steps.count==1 && savedImage.steps.first?.generatedImage=="result.png" && savedImage.steps.first?.state == .done,"native image event before turn end survives reload")
        let segmented=ChatStream()
        segmented.codex("item/agentMessage/delta",["itemId":"a","delta":"正在核实"])
        segmented.codex("item/started",["item":["type":"commandExecution","id":"t"]])
        segmented.codex("item/agentMessage/delta",["itemId":"b","delta":"第二段"])
        segmented.codex("item/completed",["item":["type":"agentMessage","id":"a","text":"正在","phase":"commentary"]])
        segmented.codex("item/agentMessage/delta",["itemId":"c","delta":"最终"])
        let steps=segmented.snapshot.activity.steps
        try check(steps.map(\.kind)==[.update,.tool,.update] && steps[0].text=="正在核实" && steps[2].text=="第二段" && segmented.snapshot.text=="最终","late and shorter completions cannot displace a new segment")
        let card="\u{e200}genui\u{e202}{\"display_automation\":{\"automation_id\":\"test\"}}\u{e201}"
        for length in 1..<card.count {
            precondition(WorkMarkdown.visible("中文"+card.prefix(length),en:false)=="中文")
        }
        try check(WorkMarkdown.visible(card,en:false).contains("定时任务") && WorkMarkdown.visible(card,en:true).contains("Codex schedule") && WorkMarkdown.visible("\u{60}"+card+"\u{60}")=="\u{60}"+card+"\u{60}","widget deltas and code sample")
        let large = String(repeating: "分段", count: 1400)
        let long = ChatStream()
        long.codex("item/agentMessage/delta", ["itemId": "a", "delta": large])
        long.codex("item/completed", ["item": ["type": "agentMessage", "text": large, "id": "a"]])
        long.codex("item/agentMessage/delta", ["itemId": "a", "delta": "late"])
        try check(long.snapshot.text == large, "long stream retained and late delta ignored")
        let previous = try JSONDecoder().decode(
            Entry.self,
            from: Data(
                #"{"id":"1C5201B1-57AA-4038-96F5-09200858B97F","text":"prior","user":false,"time":20,"contextCount":0}"#
                    .utf8))
        try check(previous.activity == nil, "existing conversations decode")
        var client = HomeChat(access: .full, sources: ["gmail", "unknown"], directory: folder)
        client.fixture = folder
        client.channelID = UUID()
        let server = try ChatHost(client)
        try check(server.tools?.sources == ["gmail"], "known sources only")
        try check(!server.invoke("work_send", [:]).1, "Home cannot dispatch Work")
        try check(memory.add(title: "本周进度", body: "SYNTHETIC_MEMORY"), "isolated memory fixture")
        for name in ["home", "memory"] {
            app.openChat()
            if name == "home" {
                app.homeAccess = .memory
                app.draft = "帮我汇总一下本周的更新"
                app.send(records: [])
            } else {
                app.homeAccess = .memory
                app.memoryChat.edit("帮我汇总一下本周的更新", access: .memory)
                app.memoryChat.send(app: app, memory: memory)
            }
            show(name)
            func text() -> String {
                if name == "memory" { return app.memoryChat.liveChat?.text ?? "" }
                return app.liveChat?.text ?? ""
            }
            func activity() -> ChatActivity? {
                if name == "memory" {
                    return app.memoryChat.liveChat?.activity ?? app.memoryChat.entries(.memory).last?.activity
                }
                return app.liveChat?.activity ?? app.activeChat?.entries.last?.activity
            }
            var sizes = Set<Int>()
            for _ in 0..<150 {
                try await wait(20)
                if !text().isEmpty { sizes.insert(text().count) }
                if sizes.count >= 2 { break }
            }
            try check(
                sizes.count >= 2
                    && text()
                        == "## 本周进度\n\n| 模块 | 状态 |\n| --- | --- |\n| **首页** | 已完成 |\n| Work | 验证中 |\n\n- 已接入实时排版\n- 正在核对 **测试",
                name + " two live frames, no child text")
            guard let flow = activity() else { throw Check.failed("no activity") }
            try check(flow.steps.count == 3 && flow.ended == nil, name + " three distinct steps in progress")
            ChatDisclosure.shared.toggle(flow.id)
            try await wait(890)
            try check(activity()?.ended == nil && text().contains("验证中"), name + " still streaming at screenshot")
            try capture(window, out.appendingPathComponent(name + "-live.png"))
            for _ in 0..<290 where app.pending != nil || app.memoryChat.busy { try await wait(25) }
            let saved = activity()
            try check(
                saved?.id == flow.id && saved?.phase == .done && saved?.completedTools == ["memory_search"],
                name + " completed activity")
            let data = try JSONEncoder().encode(saved)
            try check(
                !String(decoding: data, as: UTF8.self).contains("PRIVATE_SENTINEL"),
                name + " no raw reasoning or arguments")
            try check(
                text().isEmpty && ChatDisclosure.shared.open.contains(flow.id),
                name + " final clears draft and retains disclosure")
            try await wait(320)
            try capture(window, out.appendingPathComponent(name + "-expanded.png"))
            ChatDisclosure.shared.toggle(flow.id)
            try await wait(250)
            try capture(window, out.appendingPathComponent(name + "-collapsed.png"))
            if name == "home" {
                let last = app.activeChat?.entries.last
                try check(
                    last?.text.hasSuffix("执行状态") == true && app.activeChat?.entries.count == 2,
                    "final Markdown replaces stream once")
            }
        }
        let reload = JarvisStore(dataFolder: home)
        try check(
            reload.desk.chats.contains(where: { $0.entries.last?.activity?.steps.count == 3 }),
            "Home history round-trip")
        try check(reload.memoryChat.entries(.memory).last?.activity?.steps.count == 3, "memory history round-trip")
        app.openChat()
        app.homeAccess = .selected
        app.draft = "STREAM_ABORT"
        app.send(records: [])
        for _ in 0..<150 where app.liveChat?.text.isEmpty != false { try await wait(20) }
        try check(app.liveChat?.text == "Interrupted", "partial before cancel")
        app.cancel()
        try await wait(300)
        try check(
            app.liveChat == nil && app.activeChat?.entries.count == 1 && app.pending == nil,
            "cancel discards unfinished answer")
    }
}
