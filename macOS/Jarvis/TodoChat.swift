import SwiftUI

/// To-do discussions have their own store. Only confirmed proposals go into the task stores.
struct TodoChatHistory: Codable {
    struct Turn:Codable,Identifiable {
        var id=UUID()
        var date=Date()
        let question:String
        let answer:String
    }
    struct Thread:Codable,Identifiable {
        var id=UUID()
        var turns:[Turn]=[]
        var title:String {String((turns.first?.question ?? "").replacingOccurrences(of:"\n",with:" ").prefix(32))}
    }
    var threads:[Thread]=[]
    var selected:UUID?
    var selectedChat:Thread? {threads.first{$0.id==selected}}
    mutating func add(question:String,answer:String) {
        var thread=selectedChat ?? Thread()
        threads.removeAll{$0.id==thread.id}
        thread.turns.append(Turn(question:question,answer:answer))
        threads.insert(thread,at:0)
        selected=thread.id
    }
    static func read(_ file:URL)throws->Self {
        guard FileManager.default.fileExists(atPath:file.path) else{return Self()}
        let data=try Data(contentsOf:file)
        return try JSONDecoder().decode(Self.self,from:data)
    }
    func write(_ file:URL)throws {
        let fm=FileManager.default
        try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let data=try JSONEncoder().encode(self)
        let tmp=file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        guard fm.createFile(atPath:tmp.path,contents:data,attributes:[.posixPermissions:0o600]) else{throw CocoaError(.fileWriteUnknown)}
        defer {try? fm.removeItem(at:tmp)}
        guard rename(tmp.path,file.path)==0 else{throw CocoaError(.fileWriteUnknown)}
    }
}

struct TodoAssistantPanel:View {
    @ObservedObject var planner:TodoPlanner
    var body:some View {
        TodoChatCard(planner:planner,large:false)
            .sheet(isPresented:$planner.largeChat) {
                TodoChatCard(planner:planner,large:true)
                    .frame(minWidth:620,idealWidth:810,minHeight:440,idealHeight:565).sheetTint(.indigo)
                    .sheet(item:$planner.draft) { job in ScheduleEditor(planner:planner,job:job) }
            }
    }
}

struct TodoChatCard:View {
    @EnvironmentObject private var app:JarvisStore
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var planner:TodoPlanner
    let large:Bool
    @FocusState private var focus:Bool
    @State private var deleting=false
    private var opened:Bool {large || planner.expanded}
    private var turns:[TodoChatHistory.Turn] {planner.history.selectedChat?.turns ?? []}
    private var blank:Bool {planner.input.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty}
    private func t(_ zh:String,_ en:String)->String {app.t(zh,en)}
    var body:some View {
        let shape=RoundedRectangle(cornerRadius:opened ? 19:16,style:.continuous)
        VStack(alignment:.leading,spacing:10) {
            if opened {
                header
                if !turns.isEmpty || planner.composing || large {
                    transcript
                        .frame(height:large ? nil:184)
                        .frame(maxHeight:large ? .infinity:nil)
                }
                starters
            }
            HStack(spacing:10) {
                if !opened {Prism().frame(width:28,height:28)}
                composer.tourTarget(.request)
                if !opened {
                    AutoArchiveButton().tourTarget(.archive)
                    historyMenu
                    Button {planner.expanded=true;focus=true} label:{
                        Image(systemName:"chevron.down").frame(width:24,height:26)
                    }.buttonStyle(.plain).foregroundStyle(.secondary).help(t("展开待办对话","Expand to-do chat"))
                }
            }
            if planner.historyIssue {
                Text(t("此对话暂未保存，原有记录和定时任务未被覆盖。","Chat history is unavailable. Existing history and schedules are unchanged.")).font(.caption).foregroundStyle(.orange)
            }
            if planner.issue {Text(t("定时任务存储异常，未能保存。","Could not save scheduled tasks.")).foregroundStyle(.orange)}
        }
        .padding(.horizontal,large ? 22:15).padding(.vertical,large ? 20:opened ? 13:10)
        .background(LinearGradient(colors:[.teal.opacity(0.08),app.accent.opacity(0.09),.purple.opacity(0.075)],startPoint:.leading,endPoint:.trailing),in:shape)
        .background(Color.white.opacity(scheme == .dark ? 0.035:0.7),in:shape)
        .overlay(shape.stroke(app.accent.opacity(0.12)))
        .animation(reduce ? nil:.easeInOut(duration:0.18),value:opened)
        .onAppear {if large {focus=true}}
        .alert(t("删除这段待办对话？","Delete this chat?"),isPresented:$deleting) {
            Button(t("取消","Cancel"),role:.cancel){}
            Button(t("删除对话","Delete chat"),role:.destructive){planner.removeChat()}
        }message:{Text(t("已保存的待办和定时任务会保留。","Saved to-dos and schedules are kept."))}
        .alert(t("加入待办？","Add to to-dos?"),isPresented:Binding(
            get:{planner.proposed != nil && large==planner.largeChat},
            set:{if !$0 && large==planner.largeChat {planner.proposed=nil}}
        ),presenting:planner.proposed){ todo in
            Button(t("取消","Cancel"),role:.cancel){}
            Button(t("添加","Add")){app.persist(todo)}
        }message:{todo in Text(todo.text)}
    }
    private var header:some View {
        HStack(spacing:10) {
            Image(systemName:"sparkles").foregroundStyle(app.accent)
            Text(t("与 Jarvis 对话","Ask Jarvis")).font(.system(size:14,weight:.semibold))
            if let chat=planner.history.selectedChat {
                Text(verbatim:chat.title).lineLimit(1).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength:0)
            if !large {AutoArchiveButton().tourTarget(.archive)}
            Button {
                focus=false
                if large {planner.largeChat=false} else {planner.expanded=false}
            } label:{
                Label(large ? t("完成","Done"):t("收起","Collapse"),systemImage:large ? "checkmark":"chevron.up")
            }.buttonStyle(.plain).foregroundStyle(.secondary).fixedSize()
            historyMenu
            if !large {
                Button {focus=false;planner.largeChat=true} label:{Image(systemName:"arrow.up.left.and.arrow.down.right")}
                    .buttonStyle(.plain).foregroundStyle(.secondary).help(t("放大对话","Expand chat"))
            }
        }
    }
    private var historyMenu:some View {
        Menu {
            Button(t("新对话","New chat"),systemImage:"square.and.pencil") {planner.openChat(nil);focus=true}
            if !planner.history.threads.isEmpty {
                Divider()
                Section(t("历史记录","Chat history")) {
                    ForEach(planner.history.threads){ thread in
                        Button {
                            planner.openChat(thread.id);focus=true
                        } label:{
                            Label(thread.title,systemImage:thread.id==planner.history.selected ? "checkmark":"bubble.left")
                        }
                    }
                }
                if planner.history.selectedChat != nil {
                    Divider()
                    Button(t("删除当前对话…","Delete current chat…"),role:.destructive){deleting=true}
                }
            }
        } label: {
            Label(t("历史记录","History"),systemImage:"clock.arrow.circlepath").foregroundStyle(.secondary)
        }
        .fixedSize().menuStyle(.borderlessButton).menuIndicator(.hidden)
        .disabled(planner.composing).help(t("历史记录与新对话","History and new chat"))
        .accessibilityIdentifier("todo.chat.history")
    }
    private var composer:some View {
        HStack(alignment:.center,spacing:7) {
            TextField(t("和 Jarvis 整理待办，或设置定时任务…","Organize to-dos or schedule a briefing…"),text:$planner.input,axis:.vertical)
                .textFieldStyle(.plain).font(.system(size:14)).lineLimit(1...4)
                .focused($focus).disabled(planner.composing).padding(.vertical,7)
                .onChange(of:planner.input) { _,value in if !value.isEmpty {planner.expanded=true} }
                .chatReturn(enabled:!planner.composing && !blank) {submit()}.accessibilityIdentifier("todo.chat.input")
            if planner.composing {
                Button {planner.stopChat()} label:{
                    Image(systemName:"stop.fill").frame(width:30,height:30).background(.quaternary,in:Circle())
                }.buttonStyle(.plain).help(t("停止","Stop"))
            } else if opened || !blank {
                Button {submit()} label:{
                    Image(systemName:"arrow.up").font(.system(size:15,weight:.bold)).foregroundStyle(.white)
                        .frame(width:30,height:30).background(blank ? Color.secondary.opacity(0.22):app.accent,in:Circle())
                }.buttonStyle(.plain).disabled(blank).help(t("发送给 Jarvis","Ask Jarvis"))
            }
        }
        .padding(.leading,opened ? 13:5).padding(.trailing,opened ? 6:2).padding(.vertical,4)
        .background(Color(nsColor:.textBackgroundColor).opacity(opened ? 0.82:0.24),in:.rect(cornerRadius:14))
    }
    private var transcript:some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment:.leading,spacing:13) {
                    ForEach(turns) { turn in
                        question(turn.question)
                        HStack {
                            Prism().frame(width:22,height:22)
                            Text("Jarvis").fontWeight(.semibold)
                            Text(turn.date,style:.time).font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            WorkCopy(text:turn.answer,title:t("复制回复","Copy reply"))
                        }
                        WorkReply(source:turn.answer,english:app.english).equatable()
                    }
                    if let query=planner.asking {
                        question(query)
                        HStack {ProgressView().controlSize(.small);Text(t("Jarvis 正在整理…","Jarvis is working…")).foregroundStyle(.secondary)}
                    }
                    Color.clear.frame(height:1).id("todo-tail")
                }.padding(.trailing,8)
            }.scrollBounceBehavior(.basedOnSize)
            .onChange(of:turns.last?.id,initial:true){_,_ in proxy.scrollTo("todo-tail",anchor:.bottom)}
            .onChange(of:planner.asking){_,_ in proxy.scrollTo("todo-tail",anchor:.bottom)}
        }
    }
    private func question(_ value:String)->some View {
        HStack {
            Spacer(minLength:36)
            Text(verbatim:value).textSelection(.enabled).padding(.horizontal,12).padding(.vertical,8)
                .background(app.accent.opacity(0.11),in:.rect(cornerRadius:14))
        }
    }
    private var starters:some View {
        HStack(spacing:8) {
            ScrollView(.horizontal,showsIndicators:false) {
                HStack {
                    preset("AI 新闻","AI news","每天 9 点简报今天的 AI 新闻，附来源链接。","Daily AI news with sources at 09:00.")
                    preset("今日天气","Weather","每天 7 点报告今天的天气和出行建议，城市为","Daily weather at 07:00 for ")
                    preset("工作清单","My work","每天 8 点汇报今天需要完成的工作，附上我的未完成待办。","Summarize my open to-dos every day at 08:00.")
                }
            }
            Toggle(t("附上未完成待办","Attach open to-dos"),isOn:$planner.includeTasks).toggleStyle(.checkbox).font(.caption).fixedSize()
        }.controlSize(.small).disabled(planner.composing)
    }
    private func preset(_ zh:String,_ en:String,_ prompt:String,_ other:String)->some View {
        Button(t(zh,en)) {planner.input=t(prompt,other);focus=true}
    }
    private func submit() {
        if !blank && !planner.composing {planner.submitChat(app)}
    }
}
