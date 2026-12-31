import SwiftUI
import WebKit
import Darwin

/// Independent, explicitly started CLI, kept alive while the user visits another
/// tab. Only the signed local terminal page has the input channel. No transcript
/// is exported to disk, the app chat, or the memory service.
@MainActor final class WorkTTY: NSObject, ObservableObject, WKScriptMessageHandler, WKNavigationDelegate {
    @Published var showing=false
    @Published private(set) var running=false
    @Published private(set) var failed=false
    @Published private(set) var label=""
    @Published private(set) var pendingCommand: String?
    private weak var remoteWork: WorkSession?
    private var ptyID: String?
    private var ptyOperation: String?
    private var offset = 0
    private var remoteReader: Task<Void,Never>?
    private var remoteWriter: Task<Void,Never>?
    private var stopping = false
    private var feed: RemoteEventFeed?
    // Launching a remote process is asynchronous. A new input epoch starts
    // only after that exact feed has replied and the PTY resize has succeeded.
    @Published private var inputEpoch: UUID?
    var canInput: Bool {
        guard running, ready, !displayFailed, !stopping else { return false }
        if ptyOperation == nil { return master != nil }
        return inputEpoch != nil && feed != nil && ptyID != nil && !recovery.recovering
    }
    private func blockRemoteInput() {
        inputEpoch = nil
        if let terminal, let responder = terminal.window?.firstResponder as? NSView,
           responder === terminal || responder.isDescendant(of: terminal) {
            terminal.window?.makeFirstResponder(nil)
        }
    }
    @Published private(set) var reconnectOverlayVisible = false
    @Published private(set) var reconnectDownSince: Date?
    @Published private(set) var reconnectAttempt = 0
    @Published private(set) var reconnectGaveUp = false
    @Published private(set) var reconnectReason = ""
    private lazy var recovery = RemoteRecovery(CalmStatusReveal(revealDelay:5.0,minVisible:2.0,healthyHold:1.0)) {
        [weak self] visible, since, attempt, gaveUp, reason in
        guard let self else { return }
        if self.reconnectOverlayVisible != visible { self.reconnectOverlayVisible = visible }
        if self.reconnectDownSince != since { self.reconnectDownSince = since }
        if self.reconnectAttempt != attempt { self.reconnectAttempt = attempt }
        if self.reconnectGaveUp != gaveUp { self.reconnectGaveUp = gaveUp }
        if self.reconnectReason != reason { self.reconnectReason = reason }
    }
    var needsReconnect: Bool { ptyOperation != nil && !running }
    var isRecovering: Bool { recovery.recovering }
    func wakeRecovery() { recovery.wake() }
    func stage(_ text: String, for agent: WorkAgent, reported: [ChatCommand] = []) -> Bool {
        guard pendingCommand == nil, text.utf8.count <= 2048,
              text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil,
              let command = ChatCommand.parts(text),
              (ChatCommand.terminalCommands(agent) + reported).contains(where: {
                  $0.icon == "terminal.fill" && $0.id.lowercased() == command.0
              })
        else { return false }
        pendingCommand = text
        showing = true
        return true
    }
    func dismissCommand() { pendingCommand = nil }
    func insertCommand() {
        guard canInput, let text = pendingCommand else { return }
        if ptyID != nil {
            if enqueueRemote(Data(text.utf8)) { dismissCommand(); focus() }
            return
        }
        guard let master else { return }
        let ticket = generation
        let bytes = Data(text.utf8)
        dismissCommand()
        stdinQueue.async { [weak self] in
            do {
                try master.write(contentsOf: bytes)
                Task { @MainActor [weak self] in
                    guard let self, self.generation == ticket, self.pendingCommand == nil else { return }
                    self.focus()
                }
            } catch {
                Task { @MainActor [weak self] in
                    guard let self, self.generation == ticket else { return }
                    self.failed = true
                    if self.pendingCommand == nil { self.pendingCommand = text }
                }
            }
        }
    }
    @Published var destination: URL?
    @Published var match = ""
    func find(_ query:String, backward:Bool = false, incremental:Bool = false,
              exact:Bool = false, regex:Bool = false) {
        guard let terminal, ready else {return}
        terminal.callAsyncJavaScript("return window.findInTerminal(q,b,i,c,r)",
             arguments:["q":String(query.prefix(512)),"b":backward,"i":incremental,"c":exact,"r":regex],
             in:nil,in:.page,completionHandler:nil)
    }
    private var process:Process?
    private var master: FileHandle?
    private var terminal:WKWebView?
    private let stdinQueue=DispatchQueue(label:"local.jarvis.terminal.input")
    @Published private var ready=false
    private var buffer=Data()
    private var flushing=false
    @Published private(set) var displayFailed=false
    func retryDisplay() {
        guard let terminal, displayFailed else { return }
        restarts.removeAll()
        displayFailed=false
        webViewWebContentProcessDidTerminate(terminal)
    }
    private var displayEpoch=UUID()
    private var pendingDisplay=Data()
    private var restarts=[Date]()
    // A WebKit process is a display, not the PTY. Restarting a display must
    // never re-run a command or create another local or remote shell.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === terminal, !displayFailed else {return}
        displayEpoch=UUID()
        ready=false; flushing=false; match=""
        if !pendingDisplay.isEmpty { buffer=pendingDisplay + buffer; pendingDisplay.removeAll() }
        let now=Date()
        restarts.removeAll { now.timeIntervalSince($0)>60 }
        guard restarts.count < 2, let root=Bundle.main.resourceURL?.appendingPathComponent("Terminal") else {
            displayFailed=true; return
        }
        restarts.append(now)
        let notice=JarvisLanguage.text("[终端显示已恢复，较早的屏幕内容未保留。]","[Display restored. Earlier screen contents are unavailable.]")
        buffer=Data((notice+"\r\n").utf8) + buffer
        webView.loadFileURL(root.appendingPathComponent("index.html"),allowingReadAccessTo:root)
    }
    private var generation=UUID()
    private var cols=100,rows=32
    var page:WKWebView {
        if let terminal{return terminal}
        let config=WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(WeakTTY(self),name:"pty")
        let view=WKWebView(frame:.zero,configuration:config)
        view.navigationDelegate=self
        terminal=view
        let url=Bundle.main.resourceURL!.appendingPathComponent("Terminal",isDirectory:true)
        let entry=url.appendingPathComponent("index.html")
        if FileManager.default.fileExists(atPath:entry.path) {
            view.loadFileURL(entry,allowingReadAccessTo:url)
        } else {failed=true}
        return view
    }
    func webView(_ webView:WKWebView,decidePolicyFor action:WKNavigationAction,
                 decisionHandler:@escaping(WKNavigationActionPolicy)->Void) {
        let entry=Bundle.main.resourceURL?.appendingPathComponent("Terminal/index.html")
        decisionHandler(action.request.url?.standardizedFileURL.path==entry?.standardizedFileURL.path &&
                        action.targetFrame?.isMainFrame==true ? .allow:.cancel)
    }
    func userContentController(_ userContentController: WKUserContentController,didReceive message: WKScriptMessage) {
        guard message.webView===terminal,message.frameInfo.isMainFrame,let info=message.body as? [String:Any] else{return}
        if let text=info["url"] as? String,let url=URL(string:text), WorkMarkdown.permitted(url) {
            destination=url
        }
        if let index=info["resultIndex"] as? Int,let count=info["resultCount"] as? Int {
            match = count<0 ? "!" : (index>=0 ? "\(index+1) / \(count)" : String(count))
        }
        if let x=info["cols"] as? Int,let y=info["rows"] as? Int {
            cols=min(600,max(12,x));rows=min(300,max(3,y))
            if ptyID != nil { enqueueRemote(nil) }
            if let master {
                var size=winsize(ws_row:UInt16(rows),ws_col:UInt16(cols),ws_xpixel:0,ws_ypixel:0)
                _=ioctl(master.fileDescriptor,TIOCSWINSZ,&size)
            }
        }
        if info["ready"] as? Bool == true {ready=true;flush()}
        guard canInput else { return }
        if let text = info["input"] as? String, ptyID != nil, text.utf8.count < 1_048_576 {
            enqueueRemote(Data(text.utf8))
        } else if let text=info["input"] as? String,let master,text.utf8.count<1_048_576 {
            let bytes=Data(text.utf8)
            stdinQueue.async { try? master.write(contentsOf:bytes) }
        }
    }
    private func flush() {
        guard ready,!buffer.isEmpty,!flushing,let terminal else{return}
        let block=buffer.prefix(65536)
        buffer.removeFirst(block.count)
        flushing=true
        let epoch=displayEpoch
        pendingDisplay=Data(block)
        terminal.callAsyncJavaScript("return window.renderChunk(payload)",arguments:["payload":block.base64EncodedString()],
            in:nil,in:.page) { [weak self] result in
                guard self?.terminal === terminal, self?.displayEpoch==epoch else {return}
                if case .failure = result {
                    // The termination delegate can arrive after the JS failure.
                    // Retain this display chunk and recheck the epoch before retry.
                    self?.ready=false
                    self?.flushing=false
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.45) { [weak self,weak page = terminal] in
                        guard let self, let terminal = page, self.terminal === terminal,
                              self.displayEpoch==epoch, !self.ready else {return}
                        self.webViewWebContentProcessDidTerminate(terminal)
                    }
                    return
                }
                self?.pendingDisplay.removeAll()
                self?.flushing=false
                self?.flush()
            }
    }
    private func receive(_ data:Data) {
        buffer.append(data)
        if buffer.count>4_194_304 {
            // Skip a partial UTF-8 scalar or escape sequence at a dropped line.
            let tail=buffer.suffix(4_194_304)
            if let newline=tail.prefix(8192).firstIndex(of:10) {
                buffer=Data(tail[tail.index(after:newline)...])
            } else {
                buffer=Data(tail.drop(while:{($0 & 0xc0)==0x80}))
            }
        }
        flush()
    }
    func focus() {
        guard canInput, let terminal else{return}
        terminal.window?.makeFirstResponder(terminal)
        terminal.evaluateJavaScript("window.activeTerminal?.()")
    }
    @discardableResult private func enqueueRemote(_ bytes:Data?) -> Bool {
        guard canInput, let epoch = inputEpoch, let feed, let sid = ptyID,
              let host = remoteWork?.remoteProfile else { return false }
        let previous = remoteWriter, token = generation, width = cols, height = rows
        remoteWriter = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, self.generation == token, self.feed === feed, self.ptyID == sid,
                  self.canInput, self.inputEpoch == epoch, !Task.isCancelled else { return }
            do {
                if let bytes { try await RemoteRuntimeClient.shared.input(host,session:sid,bytes:bytes) }
                else { try await RemoteRuntimeClient.shared.resize(host,session:sid,cols:width,rows:height) }
            } catch {
                // An unacknowledged keystroke must never be sent twice.
                if self.feed === feed, self.inputEpoch == epoch {
                    self.blockRemoteInput()
                    feed.close(error)
                }
            }
        }
        return true
    }

    func reconnectNow() {
        guard let work = remoteWork, let host = work.remoteProfile, ptyOperation != nil else { return }
        recovery.retryManually { try await RemoteRuntimeClient.shared.testConnection(host) }
        if !running { start(work) }
    }

    private func consume(_ row:WorkBridge.Dict, sid:String) throws -> Bool {
        guard let verdict = row["verdict"] as? String, verdict == "live" || verdict == "exited",
              row["session_id"] as? String == sid, let next = row["next_offset"] as? Int,
              let data = row["data"] as? String, let block = Data(base64Encoded:data),
              next >= block.count, next - block.count == offset || row["truncated"] as? Bool == true
        else { throw RemoteFailure.disconnected("远端终端状态暂时无法确认。") }
        if row["truncated"] as? Bool == true { receive(Data("\r\n[scrollback truncated]\r\n".utf8)) }
        if !block.isEmpty { receive(block) }
        offset = next
        if verdict == "exited" {
            receive(Data("\r\n[exit \(row["exit_code"] as? Int ?? -1)]\r\n".utf8))
            running = false
            ptyID = nil
            ptyOperation = nil
            stopping = false
            recovery.healthy()
            return true
        }
        return false
    }

    private func runRemote(_ host:RemoteServerProfile,path:String,op:String,ticket:UUID) async {
        let client = RemoteRuntimeClient.shared
        var usePolling = false
        while generation == ticket && !Task.isCancelled {
            do {
                if try await recovery.testIfRequested() { usePolling = false }
                let readyHost = try await client.ensureReady(host)
                guard generation == ticket, !Task.isCancelled else { return }
                if ptyID == nil {
                    let result = try await client.start(readyHost,cwd:path,operationID:op,cols:cols,rows:rows)
                    guard let session = result["session_id"] as? String, result["operation_id"] as? String == op else {
                        throw RemoteFailure.untrusted("远端终端会话身份不匹配。")
                    }
                    guard generation == ticket, !Task.isCancelled else {
                        _ = try? await client.stop(readyHost,session:session,pty:true)
                        return
                    }
                    ptyID = session
                }
                guard let sid = ptyID else { return }
                let caps = client.capabilities(readyHost.id)
                let sse = !usePolling && (caps.contains("events.sse") || caps.contains("sse"))
                let stream = sse ? client.streamPtyOutput(readyHost,session:sid,offset:self.offset) : nil
                var after = offset
                let channel = RemoteEventFeed(stream:stream,poll:{
                    let row = try await client.output(readyHost,session:sid,afterOffset:after)
                    if let next = row["next_offset"] as? Int { after = next }
                    return row
                })
                feed = channel
                defer {
                    channel.close()
                    if feed === channel { blockRemoteInput(); feed = nil }
                }
                var first = true
                do {
                    for try await row in channel.pages {
                        guard generation == ticket, !Task.isCancelled else { return }
                        if try consume(row,sid:sid) { return }
                        if first {
                            if stopping {
                                _ = try await client.stop(readyHost,session:sid,pty:true)
                            } else {
                                try await client.resize(readyHost,session:sid,cols:cols,rows:rows)
                            }
                            guard generation == ticket, !Task.isCancelled else { return }
                            first = false
                            recovery.healthy()
                            if !stopping, feed === channel { inputEpoch = UUID() }
                        }
                    }
                    throw RemoteFailure.disconnected("终端输出流已断开。")
                } catch {
                    if first && sse { usePolling = true }
                    throw error
                }
            } catch {
                guard generation == ticket, !Task.isCancelled else { return }
                do { try await recovery.wait(error,host:host) } catch { return }
            }
        }
    }

    func start(_ work:WorkSession) {
        guard !running, work.surface != .desktop else { return }
        if work.remoteServerID != nil {
            guard let host = work.remoteProfile, host.allowWorkTerminal, host.sshEnabled,
                  let path = work.remoteDirectory else { failed = true; return }
            failed = false
            _ = page
            guard !failed else { return }
            remoteWork = work
            generation = UUID()
            let ticket = generation
            blockRemoteInput()
            running = true
            label = host.label + " · " + path
            if ptyOperation == nil {
                recovery.reset()
                ptyOperation = UUID().uuidString
                offset = 0
            }
            guard let op = ptyOperation else { return }
            remoteReader = Task { @MainActor [weak self] in
                await self?.runRemote(host,path:path,op:op,ticket:ticket)
            }
            return
        }
        startLocal(work)
    }
    private func startLocal(_ work:WorkSession,ssh:[String]? = nil) {
        guard !running,let folder = ssh == nil ? work.folder : WorkBridge.home,
              let binary = ssh == nil ? WorkBridge.resolve(work.agent.command) : "/usr/bin/ssh" else { failed=true;return }
        failed=false
        _ = page
        guard !failed else{return}
        let root=work.memoryApp?.home.deletingLastPathComponent() ?? ConnectorBridge.home
        var input:Int32 = -1,output:Int32 = -1
        var size=winsize(ws_row:UInt16(rows),ws_col:UInt16(cols),ws_xpixel:0,ws_ypixel:0)
        guard openpty(&input,&output,nil,nil,&size)==0 else{failed=true;return}
        let channel=FileHandle(fileDescriptor:input,closeOnDealloc:true)
        let tty=FileHandle(fileDescriptor:output,closeOnDealloc:true)
        defer {try? tty.close()}
        _=fcntl(input,F_SETNOSIGPIPE,1)
        let child=Process()
        child.executableURL=URL(fileURLWithPath:"/usr/bin/sandbox-exec")
        // BSD script provides a controlling PTY and job control. Its log sink
        // is /dev/null. All parameters are separate argv entries.
        var command=[binary] + work.access.flags(for:work.agent)+work.options.flags(work.agent)
        if ssh == nil && work.agent == .dsh {
            guard let dsh=try? DSHRuntime.terminal(binary,work.access,work.options) else {failed=true;return}
            command=dsh
        }
        child.arguments=WorkChildIsolation.arguments(root:root,directory:folder)+["/usr/bin/script","-q","/dev/null"]+command
        if let ssh {
            child.executableURL = URL(fileURLWithPath:"/usr/bin/script")
            child.arguments = ["-q","/dev/null","/usr/bin/ssh"] + ssh
        }
        child.currentDirectoryURL=folder
        child.standardInput=tty;child.standardOutput=tty;child.standardError=tty
        let inherited=ProcessInfo.processInfo.environment
        var env=inherited.filter{["HOME","USER","LOGNAME","LANG","SHELL","TMPDIR","SSH_AUTH_SOCK"].contains($0.key)}
        env["PATH"]=WorkBridge.childPath(for:binary)
        env["TERM"]="xterm-256color";env["COLORTERM"]="truecolor"
        if ssh == nil { env.merge(work.agent == .claude ? ClaudeLocal.environment() : WorkLoginScope.values(work.agent.command,in:inherited)){_,v in v} }
        child.environment=env
        generation=UUID()
        let ticket=generation
        channel.readabilityHandler={ [weak self] handle in
            let data=handle.availableData
            if data.isEmpty {handle.readabilityHandler=nil;return}
            Task {@MainActor in if self?.generation==ticket {self?.receive(data)}}
        }
        child.terminationHandler={ [weak self] proc in
            let exit=proc.terminationStatus
            Task { @MainActor in
                try? await Task.sleep(for:.milliseconds(100))
                guard let self,self.generation==ticket else{return}
                self.receive(Data("\r\n[exit \(exit)]\r\n".utf8))
                self.stop()
            }
        }
        do {
            try child.run()
            process=child;master=channel;running=true
            label = ssh == nil ? work.agent.title+" · "+folder.lastPathComponent : work.hostLabel + " · SSH"
            focus()
        } catch {channel.readabilityHandler=nil;failed=true}
    }
    func stop() {
        if ptyOperation != nil {
            stopping = true
            blockRemoteInput()
            if let feed, let sid = ptyID, let host = remoteWork?.remoteProfile {
                Task { @MainActor in
                    do { _ = try await RemoteRuntimeClient.shared.stop(host,session:sid,pty:true) }
                    catch { feed.close(error) }
                }
            } else if needsReconnect || recovery.recovering { reconnectNow() }
            return
        }
        generation=UUID()
        master?.readabilityHandler=nil
        try? master?.close()
        master=nil
        if let process,process.isRunning {process.terminate()}
        process=nil;running=false
    }
    func discard() {
        if let sid = ptyID, let host = remoteWork?.remoteProfile {
            Task { _ = try? await RemoteRuntimeClient.shared.stop(host,session:sid,pty:true) }
        } else if ptyOperation == nil { stop() }
        generation = UUID()
        remoteReader?.cancel()
        remoteReader = nil
        remoteWriter?.cancel()
        remoteWriter = nil
        blockRemoteInput()
        feed?.close()
        feed = nil
        remoteWork = nil
        ptyID = nil
        ptyOperation = nil
        stopping = false
        running = false
        recovery.reset()
        dismissCommand()
        displayEpoch=UUID(); pendingDisplay.removeAll(); restarts.removeAll(); displayFailed=false
        terminal=nil;buffer=Data();flushing=false;ready=false;showing=false;label="";match="";destination=nil
    }
}
private final class WeakTTY:NSObject,WKScriptMessageHandler {
    weak var owner:WorkTTY?
    init(_ owner:WorkTTY){self.owner=owner}
    func userContentController(_ userContentController:WKUserContentController,didReceive message:WKScriptMessage) {
        owner?.userContentController(userContentController,didReceive:message)
    }
}
private struct InteractiveTerminal:NSViewRepresentable {
    let tty:WorkTTY
    func makeNSView(context:Context)->WKWebView {tty.page}
    func updateNSView(_ view:WKWebView,context:Context) {}
}
private struct TerminalSshReconnectOverlay: View {
    @ObservedObject var tty: WorkTTY
    let en: Bool
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Label(tty.label,deskIcon:"server.rack").lineLimit(1).truncationMode(.middle).deskFont(.headline)
            HStack(spacing:10) {
                if tty.reconnectGaveUp {
                    Image(deskIcon:"exclamationmark.triangle").foregroundStyle(.orange)
                    Text(verbatim:tty.reconnectReason).textSelection(.enabled)
                } else if tty.reconnectAttempt > 0 {
                    ProgressView().controlSize(.small)
                    Text(en ? "Connection lost. Reconnecting…" : "网络中断，正在自动重连…")
                } else {
                    Label(en ? "Reconnected" : "连接已恢复",deskIcon:"checkmark.circle")
                }
                Spacer(minLength:0)
                if let since = tty.reconnectDownSince { Text(since,style:.timer).fixedSize().monospacedDigit() }
            }.deskFont(.callout)
            if tty.reconnectGaveUp || tty.reconnectAttempt > 0 {
                HStack {
                    if !tty.reconnectGaveUp {
                        Text(en ? "Attempt \(tty.reconnectAttempt)" : "第 \(tty.reconnectAttempt) 次尝试")
                            .deskFont(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(tty.reconnectGaveUp ? (en ? "Reconnect" : "重新连接") : (en ? "Reconnect now" : "立即重连")) {
                        tty.reconnectNow()
                    }.buttonStyle(.deskPrimary)
                }
            }
        }.padding(18).frame(maxWidth:370)
            .background(.black.opacity(0.54),in:.rect(cornerRadius:16))
            .glassEffect(.regular,in:.rect(cornerRadius:16))
            .environment(\.colorScheme,.dark).padding(16)
    }
}

struct TerminalSurface<Log:View>:View {
    @ObservedObject private var tabs=WorkTabs.shared
    @ObservedObject var work:WorkSession
    @ObservedObject var tty:WorkTTY
    let en:Bool
    @ViewBuilder let log:()->Log
    @State private var searching=false
    @State private var query=""
    @State private var exact=false
    @State private var regex=false
    @FocusState private var focused:Bool
    private func find(_ back:Bool=false, typing:Bool=false) {
        tty.find(query,backward:back,incremental:typing,exact:exact,regex:regex)
    }
    private func openSearch() {
        searching=true
        // Hand focus off after SwiftUI installs the field. Setting it while
        // creating the field leaves WebKit as the keyboard recipient.
        DispatchQueue.main.async {
            if searching {focused=true}
        }
    }
    private func closeSearch() {
        searching=false; query=""; tty.find("");tty.focus()
    }
    private var search:some View {
        HStack(spacing:8) {
            Image(deskIcon:"magnifyingglass").foregroundStyle(.secondary)
            TextField(en ? "Find in terminal":"查找终端内容", text:$query)
                .textFieldStyle(.plain).focused($focused)
                .onSubmit {find(NSEvent.modifierFlags.contains(.shift))}
                .onExitCommand {closeSearch()}
                .onChange(of:query){_,_ in find(typing:true)}
            Text(query.isEmpty ? "" : tty.match).deskFont(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Toggle("Aa",isOn:$exact).help(en ? "Match case":"区分大小写").onChange(of:exact){_,_ in find(typing:true)}
            Toggle(".*",isOn:$regex).help(en ? "Regular expression":"正则表达式").onChange(of:regex){_,_ in find(typing:true)}
            Button {find(true)} label:{Image(deskIcon:"chevron.up").frame(width:22,height:22)}
                .buttonStyle(DeskActionStyle(subdued: true)).help(en ? "Previous":"上一个")
            Button {find()} label:{Image(deskIcon:"chevron.down").frame(width:22,height:22)}
                .buttonStyle(DeskActionStyle(subdued: true)).help(en ? "Next":"下一个")
            Button {closeSearch()} label:{Image(deskIcon:"xmark").frame(width:22,height:22)}
                .buttonStyle(DeskActionStyle(subdued: true)).help(en ? "Close":"关闭")
        }.toggleStyle(.button).controlSize(.small).padding(7)
            .background(.quaternary,in:.rect(cornerRadius:8)).onAppear {DispatchQueue.main.async {if searching {focused=true}}}
            .deskSearchRegion()
    }
    var body:some View {
        VStack(spacing:8) {
            HStack(spacing:10) {
                DeskPageTabs(en ? "Terminal view" : "终端视图", selection: $tty.showing, [
                    .init(false, en ? "Session log" : "执行记录"),
                    .init(true, en ? "Interactive CLI" : "交互终端")
                ]).layoutPriority(1)
                if tty.running {
                    Circle().fill(tty.canInput ? Color.green : Color.orange).frame(width:6,height:6)
                    Text(verbatim:tty.label).deskFont(.caption).lineLimit(1)
                }
                Spacer()
                if tty.showing {
                    Button {openSearch()} label:{Image(deskIcon:"magnifyingglass")}
                        .deskBarControl()
                        .keyboardShortcut(tabs.current === work ? KeyboardShortcut("f",modifiers:.command):nil).help(en ? "Find in terminal":"查找终端内容")
                    if tty.running {
                        Button(en ? "End process":"结束进程"){tty.stop()}
                    } else {
                        Button(tty.needsReconnect ? (en ? "Reconnect":"重新连接") : work.remoteServerID != nil ? (en ? "Start shell":"启动终端") : (en ? "Launch \(work.agent.title)" : "启动 \(work.agent.title)")){tty.start(work)}
                            .buttonStyle(.deskPrimary).disabled(work.active)
                    }
                }
            }
            if tty.showing {
                if tty.displayFailed {
                    HStack {
                        Label(en ? "Terminal display paused" : "终端显示已暂停", deskIcon:"exclamationmark.triangle")
                        Spacer()
                        Button(en ? "Reload display" : "重新载入显示") { tty.retryDisplay() }
                    }.deskFont(.callout)
                }
                Text(tty.failed ? (en ? "Check the client installation and folder." : "请检查客户端和工作目录。") :
                     tty.running && !tty.canInput ? (en ? "Terminal input paused. Wait for the green indicator before typing." : "终端输入已暂停，请等绿灯亮起后再输入。") :
                     (en ? "This runs an independent CLI in the selected folder. Its own tools and settings apply.":"终端会在所选目录启动独立会话，使用客户端自己的工具和配置。"))
                    .deskFont(.caption).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading)
                if let pending = tty.pendingCommand {
                    HStack {
                        Text(verbatim: pending).font(.body.monospaced()).lineLimit(1).help(pending)
                        Spacer()
                        Text(en ? "Insert at the prompt, then press Return." : "等输入框就绪后插入，再按回车执行。")
                            .deskFont(.caption).foregroundStyle(.secondary)
                        Button(en ? "Dismiss" : "取消") { tty.dismissCommand() }
                        Button(en ? "Insert" : "插入") { tty.insertCommand() }.disabled(!tty.canInput)
                    }
                }
                if searching {search}
                InteractiveTerminal(tty:tty).allowsHitTesting(!tty.running || tty.canInput)
                    .padding(10).background(Color(red:0.082,green:0.086,blue:0.102))
                    .overlay {
                        if tty.reconnectOverlayVisible || tty.reconnectGaveUp {
                            TerminalSshReconnectOverlay(tty:tty,en:en)
                        }
                    }
                    .clipShape(.rect(cornerRadius:11)).task(id:tty.canInput) {
                        if tty.canInput && !searching && tabs.current === work { tty.focus() }
                    }
            } else {log()}
        }
        .deskAlert(en ? "Open an external link?" : "在浏览器打开链接？",
               isPresented:Binding(get:{tty.destination != nil},set:{if !$0{tty.destination=nil}}),
               presenting:tty.destination) { url in
            DeskAlertButton(en ? "Cancel":"取消",role:.cancel){}
            DeskAlertButton(en ? "Copy link":"复制链接") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.absoluteString,forType:.string)
            }
            DeskAlertButton(en ? "Open":"打开"){if WorkMarkdown.permitted(url){NSWorkspace.shared.open(url)}}
        } message: {url in Text(verbatim:url.absoluteString)}
    }
}
