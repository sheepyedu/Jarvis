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
            .deskSheet(isPresented:$planner.largeChat) {
                TodoChatCard(planner:planner,large:true)
                    .frame(minWidth:620,idealWidth:810,minHeight:440,idealHeight:565)
                    .deskSheet(item:$planner.draft) { job in ScheduleEditor(planner:planner,job:job) }
            }
    }
}

struct TodoChatCard:View {
    @EnvironmentObject private var app:JarvisStore
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var planner:TodoPlanner
    let large:Bool
    private var horizontalInset: CGFloat { large ? DeskSurfaceStyle.contentInset : 15 }
    @FocusState private var focus:Bool
    @State private var deleting=false
    private var opened:Bool {large || planner.expanded}
    private var turns:[TodoChatHistory.Turn] {planner.history.selectedChat?.turns ?? []}
    private var blank:Bool {planner.input.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty}
    private func t(_ zh:String,_ en:String)->String {app.t(zh,en)}
    var body:some View {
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
                if !opened {WorkAppIcon().frame(width:28,height:28)}
                composer.tourTarget(.request)
                if !opened {
                    AutoArchiveButton().tourTarget(.archive)
                    DeskBarGroup {
                        historyMenu
                        DeskBarButton("chevron.down", t("展开待办对话", "Expand to-do chat")) {
                            planner.expanded=true;focus=true
                        }
                    }
                }
            }
            if planner.historyIssue {
                Text(t("此对话暂未保存，原有记录和定时任务未被覆盖。","Chat history is unavailable. Existing history and schedules are unchanged.")).deskFont(.caption).foregroundStyle(.orange)
            }
            if planner.issue {Text(t("定时任务存储异常，未能保存。","Could not save scheduled tasks.")).foregroundStyle(.orange)}
        }
        .padding(.horizontal, horizontalInset)
        .padding(.top, large ? DeskSurfaceStyle.titledInsets().top : (opened ? 13 : 10))
        .padding(.bottom, large ? DeskSurfaceStyle.contentInset : (opened ? 13 : 10))
        .background {
            if !large {
                let radius: CGFloat = opened ? 19 : 16
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(LinearGradient(
                        colors: [.teal.opacity(0.08), app.accent.opacity(0.09), .purple.opacity(0.075)],
                        startPoint: .leading, endPoint: .trailing))
                    .opacity(scheme == .dark ? 0 : 1)
                    .deskCard(radius, lightFill: Color.white.opacity(0.7), lightBorder: app.accent.opacity(0.12))
            }
        }
        .animation(reduce ? nil:.easeInOut(duration:0.18),value:opened)
        .onAppear {if large {focus=true}}
        .deskAlert(t("删除这段待办对话？","Delete this chat?"),isPresented:$deleting) {
            DeskAlertButton(t("取消","Cancel"),role:.cancel){}
            DeskAlertButton(t("删除对话","Delete chat"),role:.destructive){planner.removeChat()}
        }message:{Text(t("已保存的待办和定时任务会保留。","Saved to-dos and schedules are kept."))}
        .deskAlert(t("加入待办？","Add to to-dos?"),isPresented:Binding(
            get:{planner.proposed != nil && large==planner.largeChat},
            set:{if !$0 && large==planner.largeChat {planner.proposed=nil}}
        ),presenting:planner.proposed){ todo in
            DeskAlertButton(t("取消","Cancel"),role:.cancel){}
            DeskAlertButton(t("添加","Add")){app.persist(todo)}
        }message:{todo in Text(todo.text)}
    }
    private var header:some View {
        HStack(spacing:10) {
            Image(deskIcon:"sparkles").foregroundStyle(app.accent)
            Text(t("与 MemoraX Work 对话","Ask MemoraX Work")).deskFont(.system(size:14,weight:.semibold))
            if let chat=planner.history.selectedChat {
                Text(verbatim:chat.title).lineLimit(1).deskFont(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength:0)
            if large {
                historyMenu
                DeskPanelClose(t("关闭", "Close"), shortcut: nil) {
                    focus = false
                    planner.largeChat = false
                }
            } else {
                AutoArchiveButton().tourTarget(.archive)
                Button {
                    focus = false
                    planner.expanded = false
                } label: {
                    Label(t("收起", "Collapse"), deskIcon: "chevron.up")
                }.deskButtonCursors(.plain).foregroundStyle(.secondary).fixedSize()
                DeskBarGroup {
                    historyMenu
                    DeskBarButton("arrow.up.left.and.arrow.down.right", t("放大对话", "Expand chat")) {
                        focus=false;planner.largeChat=true
                    }
                }
            }
        }
    }
    private var historyMenu:some View {
        DeskMenu(bar: true) {
            DeskMenuAction(t("新对话","New chat"),deskIcon:"square.and.pencil") {planner.openChat(nil);focus=true}
            if !planner.history.threads.isEmpty {
                DeskMenuSeparator()
                Text(t("历史记录", "Chat history")).deskFont(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 10).padding(.vertical, 3)
                ForEach(planner.history.threads) { thread in
                    DeskMenuChoice(thread.title, icon: "bubble.left", selected: thread.id == planner.history.selected) {
                        planner.openChat(thread.id);focus=true
                    }
                }
                if planner.history.selectedChat != nil {
                    DeskMenuSeparator()
                    DeskMenuAction(t("删除当前对话…","Delete current chat…"),role:.destructive){deleting=true}
                }
            }
        } label: {
            Image(deskIcon:"clock.arrow.circlepath")
        }
        .disabled(planner.composing).deskTooltip(t("历史记录与新对话","History and new chat"))
        .accessibilityIdentifier("todo.chat.history")
    }
    private var composer:some View {
        HStack(alignment:.center,spacing:7) {
            TextField(t("和 MemoraX Work 整理待办，或设置定时任务…","Organize to-dos or schedule a briefing…"),text:$planner.input,axis:.vertical)
                .textFieldStyle(.plain).modifier(ChatTypography(input: true)).lineLimit(1...4)
                .focused($focus).disabled(planner.composing).padding(.vertical,7)
                .onChange(of:planner.input) { _,value in if !value.isEmpty {planner.expanded=true} }
                .chatReturn(enabled:!planner.composing && !blank) {submit()}.accessibilityIdentifier("todo.chat.input")
            if planner.composing {
                Button {planner.stopChat()} label:{
                    Image(deskIcon:"stop.fill").frame(width:30,height:30).background(.quaternary,in:DeskActionStyle.iconShape)
                }.buttonStyle(DeskActionStyle()).deskTooltip(t("停止","Stop"))
            } else if opened || !blank {
                Button {submit()} label:{
                    Image(deskIcon:"arrow.up").font(.system(size:15,weight:.bold)).foregroundStyle(.white)
                        .frame(width:30,height:30).background(blank ? Color.secondary.opacity(0.22):app.accent,in:DeskActionStyle.iconShape)
                }.buttonStyle(DeskActionStyle()).disabled(blank).deskTooltip(t("发送给 MemoraX Work","Ask MemoraX Work"), keys: ["↩"])
            }
        }
        .padding(.leading,opened ? 13:5).padding(.trailing,opened ? 6:2).padding(.vertical,4)
        .background(Color(nsColor:.textBackgroundColor).opacity(opened ? 0.82:0.24),in:.rect(cornerRadius:14))
    }
    private var transcript:some View {
        ScrollViewReader { proxy in
            DeskScrollView {
                LazyVStack(alignment:.leading,spacing:13) {
                    ForEach(turns) { turn in
                        question(turn.question)
                        HStack {
                            WorkAppIcon().frame(width:22,height:22)
                            Text("MemoraX Work").fontWeight(.semibold)
                            Text(turn.date,style:.time).deskFont(.caption).foregroundStyle(.secondary)
                            Spacer()
                            WorkCopy(text:turn.answer,title:t("复制回复","Copy reply"))
                        }
                        WorkReply(source:turn.answer,english:app.english).equatable()
                    }
                    if let query=planner.asking {
                        question(query)
                        HStack {ProgressView().controlSize(.small);Text(t("MemoraX Work 正在整理…","MemoraX Work is working…")).foregroundStyle(.secondary)}
                    }
                    Color.clear.frame(height:1).id("todo-tail")
                }.modifier(ChatTypography()).padding(.trailing,8)
            }.deskSheetScroll(large ? .vertical : [], inset: horizontalInset).scrollBounceBehavior(.basedOnSize)
            .onChange(of:turns.last?.id,initial:true){_,_ in proxy.scrollTo("todo-tail",anchor:.bottom)}
            .onChange(of:planner.asking){_,_ in proxy.scrollTo("todo-tail",anchor:.bottom)}
        }
    }
    private func question(_ value:String)->some View {
        HStack {
            Spacer(minLength:36)
            TranscriptPlainText(text:value).padding(.horizontal,12).padding(.vertical,8)
                .background(app.accent.opacity(0.11),in:.rect(cornerRadius:14))
        }
    }
    private var starters:some View {
        HStack(spacing:8) {
            DeskScrollView(.horizontal,showsIndicators:false) {
                HStack {
                    preset("AI 新闻","AI news","每天 9 点简报今天的 AI 新闻，附来源链接。","Daily AI news with sources at 09:00.")
                    preset("今日天气","Weather","每天 7 点报告今天的天气和出行建议，城市为","Daily weather at 07:00 for ")
                    preset("工作清单","My work","每天 8 点汇报今天需要完成的工作，附上我的未完成待办。","Summarize my open to-dos every day at 08:00.")
                }
            }
            Toggle(t("附上未完成待办","Attach open to-dos"),isOn:$planner.includeTasks).toggleStyle(.checkbox).deskFont(.caption).fixedSize()
        }.controlSize(.small).disabled(planner.composing)
    }
    private func preset(_ zh:String,_ en:String,_ prompt:String,_ other:String)->some View {
        Button(t(zh,en)) {planner.input=t(prompt,other);focus=true}
    }
    private func submit() {
        if !blank && !planner.composing {planner.submitChat(app)}
    }
}
