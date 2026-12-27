import SwiftUI

struct WorkHostPicker: View {
    @ObservedObject var work: WorkSession
    @ObservedObject private var store = RemoteHostStore.shared
    @EnvironmentObject private var app: JarvisStore
    var compact = false
    private func status(_ host: RemoteServerProfile) -> String {
        switch store.runtimeState(host.id).phase {
        case .connecting: return app.t(" ◌ 连接中"," ◌ Connecting")
        case .reconnecting: return app.t(" ↻ 重连中"," ↻ Reconnecting")
        case .connected: return app.t(" ● 在线"," ● Online")
        default: return host.contact == .live ? app.t(" ● 在线"," ● Online") : app.t(" ○ 离线"," ○ Offline")
        }
    }
    private func settings(_ add:Bool) {
        store.addOnOpen = add; store.openSettings = true; app.showSettings = true
    }
    var body: some View {
        if work.surface != .desktop {
            Menu {
                Button { work.selectHost(nil) } label: {
                    Label(Host.current().localizedName ?? "Mac",systemImage:work.remoteServerID == nil ? "checkmark" : "desktopcomputer")
                }
                ForEach(store.profiles) { host in
                    Button { work.selectHost(host) } label: {
                        Label(host.label + status(host),
                              systemImage:work.remoteServerID == host.id ? "checkmark":"server.rack")
                    }.disabled(!host.sshEnabled || host.contact == .refused)
                }
                Divider()
                Button { settings(true) } label: { Label(app.t("添加远程服务器","Add remote server"),systemImage:"plus") }
                Button { settings(false) } label: { Label(app.t("管理服务器","Manage servers"),systemImage:"gearshape") }
            } label: {
                Label(work.hostLabel,systemImage:work.remoteServerID == nil ? "desktopcomputer":"server.rack")
                    .lineLimit(1).truncationMode(.middle)
                    .padding(.horizontal,compact ? 6:0).padding(.vertical,compact ? 3:0)
                    .background(compact ? Aizuri.well : Color.clear, in: .rect(cornerRadius: 5))
            }.menuStyle(.borderlessButton).frame(maxWidth:compact ? 125:185)
                .help(work.hostLabel + " · " + app.t("有内容时会在新标签打开","Existing work stays in its original tab"))
        }
    }
}

struct WorkRemoteDirectorySheet: View {
    @ObservedObject var work: WorkSession
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.dismiss) private var dismiss
    @State private var entry = ""
    @State private var listing: RemoteDirectory?
    @State private var error = ""
    @State private var busy = false
    @State private var ticket = UUID()
    private func browse(_ path:String, choose:Bool = false) {
        guard let host = work.remoteProfile else { return }
        entry = path; error = ""; busy = true
        let id = UUID(); ticket = id
        Task {
            defer { if ticket == id { busy = false } }
            do {
                let data = try await RemoteRuntimeClient.shared.listDirectory(host,path:path)
                guard ticket == id, host.id == work.remoteServerID else { return }
                listing = data; entry = data.path
                if choose, let target = work.selectHost(host,directory:data.path) {
                    target.remoteBranch = data.branch
                    dismiss()
                }
            } catch { if ticket == id { self.error = error.localizedDescription } }
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            SheetHeading(work.hostLabel, "server.rack", tone: Aizuri.accent).lineLimit(2)
            HStack {
                Button { browse(((listing?.path ?? "/") as NSString).deletingLastPathComponent) } label: { Image(systemName:"arrow.up") }
                    .accessibilityLabel(app.t("上一级目录", "Parent directory"))
                TextField(app.t("远端绝对路径","Remote absolute path"),text:$entry).insetField().onSubmit { browse(entry) }
                Button(app.t("前往","Go")) { browse(entry) }
            }
            if let branch = listing?.branch { Label(branch,systemImage:"arrow.triangle.branch").font(.caption) }
            List(listing?.children ?? [],id:\.self) { name in
                Button { browse(((listing?.path ?? "/") as NSString).appendingPathComponent(name)) } label: {
                    Label(name,systemImage:"folder").frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }.overlay { if busy { ProgressView() } }
            if !error.isEmpty { Text(error).font(.caption).foregroundStyle(Aizuri.warning) }
            HStack {
                Button(app.t("取消","Cancel")) { ticket = UUID(); dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(app.t("选择目录","Select folder")) { browse(entry,choose:true) }
                    .disabled(!RemoteServerProfile.validPath(entry) || busy).buttonStyle(.borderedProminent)
            }
        }.padding(20).sheetBounds(width: 500, height: 410).sheetTint(Aizuri.accent).onAppear { browse(work.remoteDirectory ?? "~") }
    }
}

struct RemoteTeamMemberSheet: View {
    @ObservedObject var work: WorkSession
    @ObservedObject private var store = RemoteHostStore.shared
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.dismiss) private var dismiss
    @State private var server = ""
    @State private var provider: WorkAgent = .codex
    @State private var directory = ""
    @State private var name = ""
    @State private var busy = false
    @State private var issue = ""
    private var hosts: [RemoteServerProfile] {
        store.profiles.filter { $0.sshEnabled && $0.contact != .refused }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            SheetHeading(app.t("添加远程成员","Add remote member"), "person.badge.plus", tone: Aizuri.accent)
            Form {
                Picker(app.t("服务器","Server"),selection:$server) {
                    ForEach(hosts) { Text($0.label).tag($0.id) }
                }.onChange(of:server) { _,id in directory = store.profile(id)?.defaultWorkDir ?? "~" }
                Picker("Agent",selection:$provider) {
                    ForEach(WorkAgent.remoteCases) { Text($0.title).tag($0) }
                }
                TextField(app.t("成员名称","Display name"),text:$name)
                TextField(app.t("工作目录","Remote workspace"),text:$directory)
            }
            Label(app.t("本机记忆：始终关闭","Local memory always off"),systemImage:"lock.shield").font(.caption)
            if hosts.isEmpty { Text(app.t("请先在设置中添加并启用服务器。","Add and enable a server in Settings first.")) }
            if !issue.isEmpty { Text(issue).foregroundStyle(Aizuri.warning) }
            HStack {
                Button(app.t("取消","Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(app.t("加入协作组","Join group")) {
                    guard let host = store.profile(server) else { return }
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            let ready = try await RemoteRuntimeClient.shared.ensureReady(host)
                            let folder = try await RemoteRuntimeClient.shared.listDirectory(ready,path:directory)
                            let tabs = WorkTabs.shared
                            let child = WorkSession(defaults:work.defaults)
                            child.memoryApp = app; child.agent = provider
                            guard tabs.other.count < 24, child.selectHost(ready,directory:folder.path) === child else { throw WorkIssue.authorization }
                            child.remoteBranch = folder.branch; child.displayName = name
                            tabs.other.append(child)
                            guard work.connect(child) else { tabs.other.removeAll{$0 === child}; throw WorkIssue.authorization }
                            await WorkGroupBoards.flush()
                            if child.boardSyncIssue { work.error = app.t("公告板同步失败，请重新连接。","Reconnect the board to finish setup.") }
                            dismiss()
                        } catch { issue = error.localizedDescription }
                    }
                }.buttonStyle(.borderedProminent).disabled(hosts.isEmpty || !RemoteServerProfile.validPath(directory))
            }
        }.disabled(busy).interactiveDismissDisabled(busy).padding(22).frame(width:425).sheetTint(Aizuri.accent).onAppear { server = hosts.first?.id ?? "" }
    }
}
