import AppKit
import ApplicationServices

#if RECEIVER
    import WebKit
    @MainActor final class TestWindow: NSWindow {
        let box = NSTextView(frame: NSRect(x: 10, y: 16, width: 250, height: 48))
        let send = NSButton(frame: NSRect(x: 270, y: 16, width: 70, height: 34))
        var location = ""
        var mailbox: URL!
        override func accessibilityDocument() -> String? { location }
        func prepare(_ suffix: String, _ folder: URL) {
            title = "Same title"
            mailbox = folder.appendingPathComponent(suffix)
            location = "app://fixture/chat/" + suffix
            send.title = "Send"
            send.setAccessibilityLabel("Send")
            send.target = self
            send.action = #selector(record)
            box.isEditable = true
            box.isRichText = false
            contentView?.addSubview(box)
            contentView?.addSubview(send)
            alphaValue = 0.02
            orderBack(nil)
        }
        @objc func record() {
            try? Data(box.string.utf8).write(to: mailbox, options: .atomic)
            box.string = ""
            let request = NSTextField(labelWithString: "[Jarvis JVR-qafinal]")
            let answer = NSTextField(labelWithString: "proof from target\nJVR-qafinal")
            request.frame = NSRect(x: 10, y: 72, width: 290, height: 18)
            answer.frame = NSRect(x: 10, y: 96, width: 290, height: 34)
            contentView?.addSubview(request)
            contentView?.addSubview(answer)
        }
    }
    @main @MainActor enum TestReceiver {
        static func main() {
            let dir = URL(fileURLWithPath: CommandLine.arguments[1])
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            var windows = [TestWindow]()
            for id in ["aaaaaaaa", "bbbbbbbb"] {
                let win = TestWindow(
                    contentRect: NSRect(x: 20, y: 20, width: 355, height: 140), styleMask: [.titled, .closable],
                    backing: .buffered, defer: false)
                win.prepare(id, dir)
                windows.append(win)
            }
            windows[1].box.string = "existing draft"
            let samples = windows
            let browser = WKWebView(frame:NSRect(x:0,y:0,width:355,height:140))
            let page = """
            <html lang="en"><body>
              <button aria-label="New chat" onclick="openChat()">New chat</button>
              <button aria-label="New Window" onclick="document.body.textContent='NO'">New Window</button>
              <div role="group" aria-label="Chat surface">
                <div role="textbox" aria-multiline="true" contenteditable="true" class="ProseMirror" aria-label="Working">preserve my draft</div>
              </div>
              <script>
              let count = 0
              function openChat() {
                const field=document.querySelector('[role=textbox]')
                field.setAttribute('aria-label', ++count === 1 ? 'Ask anything':'NO')
                if (count === 1) field.textContent='separate restored draft'
              }
              </script>
            </body></html>
            """
            var webReady = false
            var stage = 0
            _ = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
                MainActor.assumeIsolated {
                    let fm = FileManager.default
                    let windows = samples
                    if !webReady && fm.fileExists(atPath:dir.appendingPathComponent("single").path) {
                        webReady = true
                        windows[1].orderOut(nil)
                        windows[0].contentView = browser
                        windows[0].makeKeyAndOrderFront(nil)
                        browser.loadHTMLString(page,baseURL:nil)
                        return
                    }
                    if webReady && stage == 0 && fm.fileExists(atPath:dir.appendingPathComponent("busy").path) {
                        stage = 1
                        browser.evaluateJavaScript("""
                            const editor = document.querySelector('[role=textbox]');
                            if (editor.textContent==='preserve my draft') {
                                editor.textContent='';
                                editor.insertAdjacentHTML('afterend','<button id="busy" aria-label="Steer">Steer</button>');
                            }
                            """)
                    }
                    if stage == 1 && fm.fileExists(atPath:dir.appendingPathComponent("idle").path) {
                        stage = 2
                        browser.evaluateJavaScript("document.getElementById('busy').remove()")
                    }
                    if stage == 2 && fm.fileExists(atPath:dir.appendingPathComponent("saved").path) {
                        stage = 3
                        browser.evaluateJavaScript("""
                            const current = document.querySelector('[role=textbox]');
                            if (current.textContent==='separate restored draft' && count===1) current.textContent='';
                            """)
                    }
                    if stage == 3 && fm.fileExists(atPath:dir.appendingPathComponent("transcript").path) {
                        stage = 4
                        browser.evaluateJavaScript("""
                            document.querySelector('[role=textbox]').insertAdjacentHTML('beforebegin',
                              '<div id="messages" role="group" aria-label="Test chat"><p>Original message</p><p>Original answer</p></div>');
                            """)
                    }
                    if stage == 4 && fm.fileExists(atPath:dir.appendingPathComponent("remount").path) {
                        stage = 5
                        browser.evaluateJavaScript("""
                            document.getElementById("messages").innerHTML =
                              '<p>[Jarvis JVR-00000000-0000-0000-0000-000000007318]</p><p>just now</p><p>Working</p><h3 class="sr-only" aria-label="Codex said">Codex said</h3><p>Receipt</p>';
                            const oldField=document.querySelector('[role=textbox]');
                            oldField.replaceWith(oldField.cloneNode(false));
                            """)
                    }
                    if stage == 5 && fm.fileExists(atPath:dir.appendingPathComponent("partial").path) {
                        stage=6
                        browser.evaluateJavaScript("""
                            const messages=document.getElementById("messages")
                            messages.insertAdjacentHTML("beforeend",'<p>second chunk</p><p>JVR-0000</p>');
                            messages.insertAdjacentHTML("afterend",'<section role="group" aria-label="Question" id="ask"><h2>Which output?</h2><input aria-label="Your answer"><button>Submit answers</button></section>');
                            document.querySelector("#ask button").onclick=()=>{
                              if(document.querySelector("#ask input").value==="document") {
                                document.querySelector("#ask").remove();
                                messages.lastElementChild.textContent="JVR-00000000-0000-0000-0000-000000007318";
                              }
                            }
                            """)
                    }
                    if stage==6 && fm.fileExists(atPath:dir.appendingPathComponent("choices").path) {
                        stage=7
                        browser.evaluateJavaScript("""
                            document.getElementById("messages").insertAdjacentHTML("afterend",'<section role="group" aria-label="Question" id="pick"><h2>Choose format?</h2><input type="radio" name="q" aria-label="PDF"><input type="radio" name="q" aria-label="Slides"><button>Submit answers</button></section>');
                            document.querySelector("#pick button").onclick=()=>{
                                if(document.querySelector("#pick input").checked) document.querySelector("#pick").remove();
                            }
                            """)
                    }
                    if stage == 7 && fm.fileExists(atPath:dir.appendingPathComponent("unrelated").path) {
                        stage = 8
                        browser.evaluateJavaScript("""
                            document.getElementById("messages").innerHTML = '<p>Different message</p><p>Unrelated reply</p>';
                            document.querySelector('[role=textbox]').textContent = '[Jarvis JVR-00000000-0000-0000-0000-000000007318]';
                            """)
                    }
                    if fm.fileExists(atPath: dir.appendingPathComponent("switch").path) {
                        windows[0].location = "app://fixture/chat/cccccccc"
                        if windows[1].box.string == "existing draft" {
                            fm.createFile(atPath: dir.appendingPathComponent("changed").path, contents: nil)
                        }
                    }
                }
            }
            app.run()
        }
    }
#else
    @main @MainActor enum NativeRouteChecks {
        static func main() async throws {
            guard let pid = Int32(CommandLine.arguments[1]), AXIsProcessTrusted() else {
                throw WorkIssue.authorization
            }
            precondition(!DesktopRoute.isNewChat("新建窗口") && !DesktopRoute.isNewChat("New Window"))
            precondition(DesktopRoute.isNewChat("新聊天") && DesktopRoute.isNewChat("New chat"))
            precondition(["Stop","引导","Steer","移除附件","Remove file"].allSatisfy { DesktopRoute.blocksNavigation($0) })
            precondition(DesktopRoute.emptyDraft("\n", classes: ["ProseMirror"]))
            precondition(!DesktopRoute.emptyDraft("\n", classes: []))
            precondition(!DesktopRoute.emptyDraft(" work ", classes: ["ProseMirror"]))
            precondition(!DesktopRoute.emptyDraft(" ", classes: [], antigravity: true))
            precondition(DesktopRoute.finishedAgentReply(["one", "two JVR-abc"], key: "JVR-abc") == "one\ntwo")
            precondition(DesktopRoute.finishedAgentReply(["one JVR-abc."], key: "JVR-abc") == nil)
            precondition(DesktopRoute.finishedAgentReply(["one JVR-xyz"], key: "JVR-abc") == nil)
            precondition(DesktopRoute.finishedAgentReply(["JVR-abc"], key: "JVR-abc") == nil)
            print("PASS placeholder, nonempty draft and agent-only soft line break rules")
            let folder = URL(fileURLWithPath: CommandLine.arguments[2])
            let fm = FileManager.default
            var routes = [DesktopRoute]()
            for _ in 0..<30 {
                routes = DesktopRoute.scan(.test).filter { $0.pid == pid }
                if routes.count == 2 { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            let app = AXUIElementCreateApplication(pid)
            guard let a = routes.first(where: { $0.path.hasSuffix("/aaaaaaaa") }),
                let b = routes.first(where: { $0.path.hasSuffix("/bbbbbbbb") }), a.name == b.name, a.id != b.id
            else {
                for n in DesktopRoute.walk(app, limit: 20) {
                    print(
                        DesktopRoute.string(n, "AXRole"), DesktopRoute.string(n, "AXSubrole"),
                        DesktopRoute.string(n, "AXDocument"), DesktopRoute.string(n, "AXDescription"))
                }
                print("Test routes", routes.count)
                exit(2)
            }
            do {
                try await b.deliver("wrong")
                exit(3)
            } catch WorkIssue.authorization {}
            try await a.deliver("sent to A")
            let got = try String(contentsOf: folder.appendingPathComponent("aaaaaaaa"), encoding: .utf8)
            guard got == "sent to A", !fm.fileExists(atPath: folder.appendingPathComponent("bbbbbbbb").path) else {
                exit(4)
            }
            guard try a.response("JVR-qafinal") == "proof from target", try a.response("JVR-unrelated") == nil else {
                exit(8)
            }
            print("PASS read back a matching multi-line receipt and reject an unrelated nonce")
            fm.createFile(atPath: folder.appendingPathComponent("switch").path, contents: nil)
            try await Task.sleep(for: .milliseconds(300))
            guard fm.fileExists(atPath: folder.appendingPathComponent("changed").path) else { exit(5) }
            do {
                try await a.deliver("stale")
                exit(6)
            } catch WorkIssue.authorization {}
            print(
                "PASS macOS AX test process, two identical titles, exact window delivery, draft preserved, stale session refused"
            )
            guard NSRunningApplication(processIdentifier:pid)?.bundleIdentifier == "local.jarvis.tests.receiver",
                  WorkAgent.codex.applicationIdentifier == "local.jarvis.tests.receiver" else {exit(9)}
            do { _ = try await DesktopRoute.fresh(.codex);exit(10) }
            catch DesktopRoute.NewChatIssue.ambiguous {}
            fm.createFile(atPath:folder.appendingPathComponent("single").path,contents:nil)
            try await Task.sleep(for:.milliseconds(1200))
            do {
                do { _ = try await DesktopRoute.fresh(.codex); exit(13) }
                catch DesktopRoute.NewChatIssue.draft {}
                fm.createFile(atPath:folder.appendingPathComponent("busy").path,contents:nil)
                try await Task.sleep(for:.milliseconds(350))
                do { _ = try await DesktopRoute.fresh(.codex); exit(14) }
                catch DesktopRoute.NewChatIssue.busy {}
                fm.createFile(atPath:folder.appendingPathComponent("idle").path,contents:nil)
                try await Task.sleep(for:.milliseconds(350))
                do { _ = try await DesktopRoute.fresh(.codex); exit(15) }
                catch DesktopRoute.NewChatIssue.restoredDraft {}
                fm.createFile(atPath:folder.appendingPathComponent("saved").path,contents:nil)
                try await Task.sleep(for:.milliseconds(350))
                let first = try await DesktopRoute.fresh(.codex)
                let again = try await DesktopRoute.fresh(.codex)
                let final = DesktopRoute.attribute(app,"AXWindows") as? [AXUIElement] ?? []
                guard first.usable(),first.id == again.id,final.count == 1,CFEqual(first.window,a.window) else {exit(11)}
                print("PASS isolated WebKit New Chat in one original window, duplicate suppressed, draft, busy and multiple windows refused")
                func advance(_ name:String) async throws {
                    fm.createFile(atPath:folder.appendingPathComponent(name).path,contents:nil)
                    try await Task.sleep(for:.milliseconds(500))
                }
                try await advance("transcript")
                guard let pin = DesktopRoute.pinned(first.content), pin.valid() else {exit(16)}
                let previous = pin.input
                pin.confirm("[Jarvis JVR-00000000-0000-0000-0000-000000007318]")
                try await advance("remount")
                guard let next = DesktopRoute.pinned(first.content), !CFEqual(previous,next.input),
                      pin.valid(), pin.matchesComposer(next.input,in:first.content) else {exit(17)}
                let live=DesktopRoute(id:"fixture",provider:.codex,name:"",pid:pid,window:first.window,content:first.content,path:"fixture",anchor:pin)
                let key="JVR-00000000-0000-0000-0000-000000007318"
                var chunks=[String]()
                guard try live.response(key,preview:{chunks.append($0)})==nil, chunks==["Receipt"] else {print("first",chunks);exit(20)}
                try await advance("partial")
                guard try live.response(key,preview:{chunks.append($0)})==nil,
                      chunks.last=="Receipt\nsecond chunk" else {print("chunks",chunks);exit(21)}
                guard let ask=DesktopQuestionForm.find(in:live),ask.question.title=="Which output?",ask.question.allowsText,
                      await ask.submit("document",route:live,valid:{true}) else {
                    for n in DesktopRoute.walk(live.content,limit:55) {
                        print(DesktopRoute.string(n,"AXRole"),DesktopQuestionForm.label(n))
                    }
                    exit(22)
                }
                try await Task.sleep(for:.milliseconds(300))
                guard try live.response(key)=="Receipt\nsecond chunk",DesktopQuestionForm.find(in:live)==nil else {exit(23)}
                print("PASS real AX WebKit snapshots, partial nonce suppression, structured question, typed answer, verified completion")
                try await advance("choices")
                guard let pick=DesktopQuestionForm.find(in:live),
                    pick.question.choices.map(\.label)==["PDF","Slides"],
                    await pick.submit("PDF",route:live,valid:{true}) else {
                    print("Unrecognized choice form",DesktopQuestionForm.find(in:live)?.question as Any);exit(24)
                }
                try await Task.sleep(for:.milliseconds(320))
                guard DesktopQuestionForm.find(in:live)==nil else {exit(25)}
                print("PASS AX radio choice, selected-state verification and form submission")
                try await advance("unrelated")
                guard !pin.valid() else {exit(18)}
                print("PASS restored draft preserved, remounted editor matched to transcript, receipt in unrelated draft rejected")
            } catch {
                print("Single-window check:",error)
                for node in DesktopRoute.walk(app,limit:160) {
                    let role = DesktopRoute.string(node,"AXRole")
                    if ["AXTextArea","AXWebArea","AXButton","AXTextField","AXWindow"].contains(role) {
                        print(role,DesktopRoute.string(node,"AXTitle"),DesktopRoute.string(node,"AXDescription"),
                              DesktopRoute.attribute(node,"AXDOMClassList") ?? "-",DesktopRoute.string(node,"AXValue").count)
                    }
                }
                exit(12)
            }
        }
    }
#endif
