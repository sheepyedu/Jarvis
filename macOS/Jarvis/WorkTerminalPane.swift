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
        guard running, let master, let text = pendingCommand else { return }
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
    private var ready=false
    private var buffer=Data()
    private var flushing=false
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
            if let master {
                var size=winsize(ws_row:UInt16(rows),ws_col:UInt16(cols),ws_xpixel:0,ws_ypixel:0)
                _=ioctl(master.fileDescriptor,TIOCSWINSZ,&size)
            }
        }
        if info["ready"] as? Bool == true {ready=true;flush()}
        if let text=info["input"] as? String,let master,text.utf8.count<1_048_576 {
            let bytes=Data(text.utf8)
            stdinQueue.async { try? master.write(contentsOf:bytes) }
        }
    }
    private func flush() {
        guard ready,!buffer.isEmpty,!flushing,let terminal else{return}
        let block=buffer.prefix(65536)
        buffer.removeFirst(block.count)
        flushing=true
        terminal.callAsyncJavaScript("return window.renderChunk(payload)",arguments:["payload":block.base64EncodedString()],
            in:nil,in:.page) { [weak self] result in
                guard self?.terminal === terminal else {return}
                if case .failure = result {self?.failed=true}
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
        guard let terminal else{return}
        terminal.window?.makeFirstResponder(terminal)
        terminal.evaluateJavaScript("window.activeTerminal?.()")
    }
    func start(_ work:WorkSession) {
        guard !running,let folder=work.folder,let binary=WorkBridge.resolve(work.agent.command) else{failed=true;return}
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
        child.arguments=WorkChildIsolation.arguments(root:root,directory:folder)+["/usr/bin/script","-q","/dev/null",binary]
            + work.access.flags(for:work.agent)+work.options.flags(work.agent)
        child.currentDirectoryURL=folder
        child.standardInput=tty;child.standardOutput=tty;child.standardError=tty
        let inherited=ProcessInfo.processInfo.environment
        var env=inherited.filter{["HOME","USER","LOGNAME","LANG","SHELL","TMPDIR","SSH_AUTH_SOCK"].contains($0.key)}
        env["PATH"]=WorkBridge.childPath(for:binary)
        env["TERM"]="xterm-256color";env["COLORTERM"]="truecolor"
        env.merge(work.agent == .claude ? ClaudeLocal.environment() : WorkLoginScope.values(work.agent.command,in:inherited)){_,v in v}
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
            label=work.agent.title+" · "+folder.lastPathComponent
            focus()
        } catch {channel.readabilityHandler=nil;failed=true}
    }
    func stop() {
        generation=UUID()
        master?.readabilityHandler=nil
        try? master?.close()
        master=nil
        if let process,process.isRunning {process.terminate()}
        process=nil;running=false
    }
    func discard() {
        stop()
        dismissCommand()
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
            Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
            TextField(en ? "Find in terminal":"查找终端内容", text:$query)
                .textFieldStyle(.plain).focused($focused)
                .onSubmit {find(NSEvent.modifierFlags.contains(.shift))}
                .onExitCommand {closeSearch()}
                .onChange(of:query){_,_ in find(typing:true)}
            Text(query.isEmpty ? "" : tty.match).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Toggle("Aa",isOn:$exact).help(en ? "Match case":"区分大小写").onChange(of:exact){_,_ in find(typing:true)}
            Toggle(".*",isOn:$regex).help(en ? "Regular expression":"正则表达式").onChange(of:regex){_,_ in find(typing:true)}
            Button {find(true)} label:{Image(systemName:"chevron.up")}.help(en ? "Previous":"上一个")
            Button {find()} label:{Image(systemName:"chevron.down")}.help(en ? "Next":"下一个")
            Button {closeSearch()} label:{Image(systemName:"xmark")}.help(en ? "Close":"关闭")
        }.toggleStyle(.button).controlSize(.small).padding(7)
            .background(.quaternary,in:.rect(cornerRadius:8)).onAppear {DispatchQueue.main.async {if searching {focused=true}}}
    }
    var body:some View {
        VStack(spacing:8) {
            HStack(spacing:10) {
                Picker("",selection:$tty.showing){
                    Text(en ? "Session log":"执行记录").tag(false)
                    Text(en ? "Interactive CLI":"交互终端").tag(true)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                if tty.running {
                    Circle().fill(.green).frame(width:6,height:6)
                    Text(verbatim:tty.label).font(.caption).lineLimit(1)
                }
                Spacer()
                if tty.showing {
                    Button {openSearch()} label:{Image(systemName:"magnifyingglass")}
                        .keyboardShortcut(tabs.current === work ? KeyboardShortcut("f",modifiers:.command):nil).help(en ? "Find in terminal":"查找终端内容")
                    if tty.running {
                        Button(en ? "End process":"结束进程"){tty.stop()}
                    } else {
                        Button(en ? "Launch \(work.agent.title)" : "启动 \(work.agent.title)"){tty.start(work)}
                            .buttonStyle(.borderedProminent).disabled(work.active)
                    }
                }
            }
            if tty.showing {
                Text(tty.failed ? (en ? "Check the client installation and folder." : "请检查客户端和工作目录。") :
                     (en ? "This runs an independent CLI in the selected folder. Its own tools and settings apply.":"终端会在所选目录启动独立会话，使用客户端自己的工具和配置。"))
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading)
                if let pending = tty.pendingCommand {
                    HStack {
                        Text(verbatim: pending).font(.body.monospaced()).lineLimit(1).help(pending)
                        Spacer()
                        Text(en ? "Insert at the prompt, then press Return." : "等输入框就绪后插入，再按回车执行。")
                            .font(.caption).foregroundStyle(.secondary)
                        Button(en ? "Dismiss" : "取消") { tty.dismissCommand() }
                        Button(en ? "Insert" : "插入") { tty.insertCommand() }.disabled(!tty.running)
                    }
                }
                if searching {search}
                InteractiveTerminal(tty:tty).padding(10).background(Color(red:0.082,green:0.086,blue:0.102))
                    .clipShape(.rect(cornerRadius:11)).task {try? await Task.sleep(for:.milliseconds(200));if !Task.isCancelled && !searching && tabs.current === work {tty.focus()}}
            } else {log()}
        }
        .alert(en ? "Open an external link?" : "在浏览器打开链接？",
               isPresented:Binding(get:{tty.destination != nil},set:{if !$0{tty.destination=nil}}),
               presenting:tty.destination) { url in
            Button(en ? "Cancel":"取消",role:.cancel){}
            Button(en ? "Copy link":"复制链接") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.absoluteString,forType:.string)
            }
            Button(en ? "Open":"打开"){if WorkMarkdown.permitted(url){NSWorkspace.shared.open(url)}}
        } message: {url in Text(verbatim:url.absoluteString)}
    }
}
