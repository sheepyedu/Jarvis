import SwiftUI

@main @MainActor enum MessageActionsChecks {
    static func main() async throws {
        let draft = "  已写好的草稿 @文档\n保留换行\n"
        let quoted = TranscriptQuote.draft(draft,replyingTo:"/plan\r\n\r\n下一步",by:"小组 A\nCodex",english:false)
        let parts = TranscriptQuote.split(quoted)
        precondition(parts?.header == "回复 小组 A Codex：" && parts?.rest == draft)
        precondition(parts?.excerpt == "/plan\n\n下一步")
        precondition(quoted.hasPrefix("> 回复 ") && quoted.contains("\n> /plan\n>\n> 下一步\n\n"))
        let second = TranscriptQuote.draft("",replyingTo:quoted,by:"You",english:true)
        precondition(TranscriptQuote.split(second)?.excerpt == draft.trimmingCharacters(in:.whitespacesAndNewlines))
        precondition(TranscriptQuote.split(second)?.rest == "")
        let huge = String(repeating:"👩‍🔬",count:550)
        let clip = TranscriptQuote.draft("",replyingTo:huge,by:"Claude Code",english:true)
        precondition(TranscriptQuote.split(clip)?.excerpt == String(huge.prefix(499)) + "…")
        precondition(TranscriptQuote.split("> Replying to You:\nhello") == nil)
        precondition(TranscriptQuote.draft(draft,replyingTo:"  ",by:"You",english:true) == draft)
        print("PASS quote, nesting, line endings, Unicode limit, command as quoted text, draft preserved")

        let code = "    let fence = \"\u{60}\u{60}\u{60}\"\r\n\r\n" + String(repeating: "// 测试 👩‍🔬\n", count: 100)
        let reference = TranscriptQuote.Reference.code(code, language: "swift", by: "MemoraX Work", english: false)
        let python = TranscriptQuote.Reference.code("print(42)", language: "python", by: "MemoraX Work", english: true)
        var composer = TranscriptQuote.Draft(draft)
        composer.references = [reference, python]
        let restored = TranscriptQuote.Draft(composer.message)
        precondition(restored.text == draft && restored.references.map(\.language) == ["swift", "python"])
        precondition(restored.references.first?.markdown == reference.markdown && reference.lineCount == 102)
        precondition(restored.message == composer.message && restored.byteCount == composer.message.utf8.count)
        let program = WorkMarkdown(reference.markdown)
        guard program.blocks.count == 1, case .snippet(let snippet) = program.blocks[0].content else {
            preconditionFailure("A code quote must render as one fenced block")
        }
        precondition(snippet.language == "swift" && snippet.code == code.replacingOccurrences(of: "\r\n", with: "\n"))
        composer.references.removeFirst()
        precondition(composer.text == draft && !composer.message.contains("fence"))
        composer.text = ""
        precondition(!composer.isEmpty && TranscriptQuote.Draft(composer.message).text.isEmpty)
        composer.append(restored.message)
        precondition(composer.references.count == 3 && composer.text == draft)
        print("PASS long code, indentation, nested fence, multiple references, removal and retry")

        let plain = "页面 https://example.org/page 和 \u{60}https://example.org/script\u{60} [拒绝](file:///tmp/test) https://user:password@example.org"
        guard case .prose(let body,_) = WorkMarkdown(plain).blocks.first?.content else { preconditionFailure() }
        precondition(body.runs.compactMap(\.link).map(\.absoluteString) == ["https://example.org/page"])
        print("PASS explicit web address detection, inline code, credentials and file scheme guarded")
        // The same paragraph previously dropped KaTeX as soon as a local file was present.
        let mixed = "圆 $x^2+y^2=25$ [预览](audit.pdf) 与 [图纸](图纸.pdf) [网站](https://example.org)"
        guard case .prose(let paragraph,_) = WorkMarkdown(mixed).blocks.first?.content else { preconditionFailure() }
        let (linked, files) = ChatRichParagraph.linkedText(paragraph)
        precondition(files.count == 2 && files[0].path == "audit.pdf" && InlineMath.contains(linked))
        let rendered = await MathTypesetter.shared.html(InlineMath.parts(linked, inlineFiles:files.count))
        guard let rendered else { preconditionFailure("Missing bundled KaTeX") }
        precondition(rendered.contains("<math") && rendered.contains("jarvis-file://inline/0")
                     && rendered.contains("jarvis-file://inline/1") && rendered.contains("https://example.org"))
        precondition(!rendered.contains("audit.pdf") && !rendered.contains("$x^2"))
        for uri in ["jarvis-file://inline/2","jarvis-file://other/0","jarvis-file://inline/00",
                    "jarvis-file://inline/-1","jarvis-file://inline/0?a","jarvis-file://inline/0#b",
                    "file:///0","javascript:alert(1)"] {
            precondition(InlineMath.fileIndex(URL(string:uri)!,count:files.count) == nil)
        }
        var forged = AttributedString("<img src=x>")
        forged.link = URL(string:"jarvis-file://inline/0")
        precondition(InlineMath.parts(forged,inlineFiles:1).first?.text == "&lt;img src=x&gt;")
        precondition(!InlineMath.parts(linked).contains { $0.text.contains("jarvis-file:") })
        print("PASS mixed inline formula, local/remote links, forged links, no paths in markup")

        let goal = ChatActivity.Step(id:"g",kind:.update,text:"OK 🧪",state:.done)
        var turn = ChatActivity(steps:[goal])
        precondition(ChatActivityView.displayed(turn,reply:goal.text).count == 1)
        turn.finish(.done)
        precondition(ChatActivityView.displayed(turn,reply:goal.text + "\n").isEmpty)
        precondition(turn.steps == [goal] && ChatActivityView.displayed(turn,reply:"OK").count == 1)
        let tool = ChatActivity.Step(id:"t",kind:.tool,text:"OK 🧪",state:.done)
        turn.steps = [goal,tool,goal]
        precondition(ChatActivityView.displayed(turn,reply:goal.text) == [goal,tool])
        turn.steps = [goal,tool]
        precondition(ChatActivityView.displayed(turn,reply:goal.text) == turn.steps)
        turn.steps = [.init(id:"image:1",kind:.update,text:goal.text,state:.done)]
        precondition(ChatActivityView.displayed(turn,reply:goal.text) == turn.steps)
        turn.steps = [goal]; turn.phase = .failed
        precondition(ChatActivityView.displayed(turn,reply:goal.text) == turn.steps)
        print("PASS completed text dedup only, no history mutation, tools, images and errors preserved")
        let fs = FileManager.default
        let fixture = fs.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        let base = fixture.appendingPathComponent("scope",isDirectory:true)
        let neighbor = fixture.appendingPathComponent("scope-other",isDirectory:true)
        try fs.createDirectory(at:base,withIntermediateDirectories:true)
        defer { try? fs.removeItem(at:fixture) }
        try fs.createDirectory(at:neighbor,withIntermediateDirectories:true)
        let reminder = ExtraSource.info("apple-reminders")!
        let marker = reminder.file(fixture,"failure")
        try fs.createDirectory(at:reminder.location(fixture),withIntermediateDirectories:true)
        for invalid in ["", "bad message", String(repeating:"x",count:129)] {
            try Data(invalid.utf8).write(to:marker)
            precondition(reminder.failureCode(fixture) == nil)
        }
        try Data("permission\n".utf8).write(to:marker)
        let problem = reminder.failureCode(fixture)
        precondition(problem == "permission")
        precondition(ExtraSourcePanel.message(problem,source:reminder.id,english:false).contains("隐私与安全性 → 提醒事项"))
        precondition(ExtraSourcePanel.message(problem,source:reminder.id,english:true).contains("Privacy & Security → Reminders"))
        precondition(!ExtraSourcePanel.message("reminders_read",source:reminder.id,english:true).contains("Privacy"))
        try fs.removeItem(at:marker)
        precondition(reminder.failureCode(fixture) == nil)
        print("PASS persisted permission, bounded failure marker, read failure and recovery")
        let sample = base.appendingPathComponent("示例 文档.swift")
        let other = neighbor.appendingPathComponent("test.swift")
        try Data().write(to:sample)
        try Data().write(to:other)
        try fs.createSymbolicLink(at:base.appendingPathComponent("link.swift"),withDestinationURL:other)
        try fs.createSymbolicLink(at:base.appendingPathComponent("dir"),withDestinationURL:neighbor)
        let selectedFile = base.appendingPathComponent("季度报告 #1 100%.pdf")
        try Data().write(to: selectedFile)
        try Data().write(to: neighbor.appendingPathComponent(selectedFile.lastPathComponent))
        let attachment = TranscriptFile.attachment(selectedFile)
        precondition(attachment.regular(in: base) == selectedFile.resolvingSymlinksInPath())
        precondition(attachment.regular(in: neighbor) == nil)
        precondition(TranscriptFile.attachment(base.appendingPathComponent("link.swift")).resolve(in: base) == nil)
        precondition(MaterialFileType(extension: attachment.ext) == .pdf && attachment.previewable)
        precondition(!TranscriptFile.attachment(base.appendingPathComponent("demo.zip")).previewable)
        print("PASS composer attachments keep literal names, scope and preview types")
        let md = "[文件](示例%20文档.swift#L7) \u{60}示例 文档.swift:42:5\u{60} [位置](<示例 文档.swift>) [重复](示例%20文档.swift#L7)"
        let paths = TranscriptFile.candidates(in:md)
        precondition(TranscriptFile.candidates(in:"文件 ./src/module.swift:18:2。").first?.path == "src/module.swift")
        precondition(TranscriptFile.candidates(in:"https://example.org/File.swift").isEmpty)
        let rootAlias = fixture.appendingPathComponent("alias")
        try fs.createSymbolicLink(at:rootAlias,withDestinationURL:base)
        precondition(paths.allSatisfy { $0.resolve(in:rootAlias) == nil })
        precondition(paths.count == 3 && paths.map(\.location) == ["#L7",":42:5",""])
        precondition(paths.allSatisfy { $0.resolve(in:base)?.path == sample.resolvingSymlinksInPath().path })
        precondition(TranscriptFile.parse(sample.absoluteString)?.resolve(in:base) != nil)
        precondition(TranscriptFile.parse(sample.path)?.resolve(in:base) != nil)
        for forbidden in ["/etc/passwd",other.path,"../scope-other/test.swift","./../scope-other/test.swift",
                          "%2e%2e%2fscope-other/test.swift",".hidden",".ssh/config","~/.ssh/id_rsa","link.swift",
                          "dir/test.swift","file://remote/path.txt","javascript:open('bad')","//remote/home/file.txt",
                          "https://example.org/file.txt","data:abc","missing.swift"] {
            precondition(TranscriptFile.parse(forbidden)?.resolve(in:base) == nil,forbidden)
        }
        NSApplication.shared.setActivationPolicy(.accessory)
        let window = NSWindow(contentRect:NSRect(x:-9000,y:-9000,width:440,height:400),
                              styleMask:.borderless,backing:.buffered,defer:false)
        let quote = TranscriptQuote.draft("请给我看完整的修改。",replyingTo:"已核对示例文件。",by:"Codex",english:false)
        let sampleUI = VStack(alignment:.leading,spacing:14) {
            TranscriptUserText(text:quote)
                .padding(12).background(Color.blue.opacity(0.09),in:.rect(cornerRadius:14))
            WorkCodePanel(snippet:.init(language:"swift",code:"let count = 42"),
                          english:false, showPreview:false)
                .environment(\.transcriptQuote,{ _ in preconditionFailure("unexpected action") })
            TranscriptFiles(source:md,root:base,english:false)
        }.padding(18).frame(width:440).fixedSize(horizontal:false,vertical:true)
            .background(Color.white).environment(\.colorScheme,.light)
        let view = NSHostingView(rootView:sampleUI)
        window.contentView = view
        let initial = view.fittingSize
        for _ in 0..<50 {
            try await Task.sleep(for:.milliseconds(60))
            if view.fittingSize.height > initial.height { break }
        }
        let size = view.fittingSize
        window.setContentSize(size)
        view.layoutSubtreeIfNeeded()
        precondition(size.width == 440 && size.height > initial.height && !window.isVisible)
        let data = view.bitmapImageRepForCachingDisplay(in:view.bounds)!
        view.cacheDisplay(in:view.bounds,to:data)
        let output = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        try data.representation(using:.png,properties:[:])!.write(to:output.appendingPathComponent("quote-and-files.png"))
        print("PASS hidden window, code controls, quote and local files loaded",size)
        try fs.removeItem(at:sample)
        try fs.createSymbolicLink(at:sample,withDestinationURL:other)
        precondition(paths.allSatisfy { $0.resolve(in:base) == nil })
        precondition(TranscriptFile.candidates(in:String(repeating:"a",count:262145)+md).isEmpty)
        let many = (1...100).map { "[\($0)](doc\($0).swift)" }.joined(separator:" ")
        precondition(TranscriptFile.candidates(in:many).count == 40)
        print("PASS local paths, line anchor, URL encoding, dedup, size limits, outside scope, symlink changes")
    }
}
