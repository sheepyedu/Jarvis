import SwiftUI

struct PeopleView: View {
    var librarySample = false
    var query = ""
    var resetSearch: () -> Void = {}
    var standaloneSearch: Binding<String>?
    var managedVisibility = false
    var privateOnly = false
    @State private var project = TaskMembership.unchanged
    @EnvironmentObject var app: JarvisStore
    @EnvironmentObject var store: MemoryStore
    @Environment(\.accessibilityReduceMotion) private var reduce
    @AppStorage("jarvis.people.hideSample") private var hideSample = false
    private var preview: Bool {
        librarySample || (!hideSample && !store.records.contains { $0.category == .people })
    }
    @ObservedObject private var hub = ConnectorHub.shared
    // Keep one successful result per authorized account in this view only.
    // Changing an unrelated source must not make everyone on the map move.
    struct ActivitySource: Equatable, Sendable {
        let sync: Date?
        let latest: Date?
        let package: String?
        let hour: Int
    }
    struct ActivityRequest: Equatable, Sendable {
        let source: ActivitySource
        let keys: Set<String>
        let chatNames: [String: String]
    }
    // Only the refresh task observes route visibility. Re-evaluating all
    // 50–100 buttons when a board fades out defeats the point of reusing it.
    private struct ActivityRefresh: View {
        @EnvironmentObject private var app: JarvisStore
        let managed: Bool
        let requests: [String: ActivityRequest]
        let load: @MainActor ([String: ActivityRequest]) async -> Void
        var body: some View {
            let active = !managed || (app.section == .memory && app.memoryCategory == .people)
            Color.clear.frame(width: 0, height: 0).accessibilityHidden(true).allowsHitTesting(false)
                .task(id: active ? requests : nil) {
                    if active && !Task.isCancelled { await load(requests) }
                }
        }
    }
    struct ActivityResult: Sendable {
        let request: ActivityRequest
        let counts: [String: Int]
    }
    @State private var activityCache: [String: ActivityResult] = [:]

    private var activitySources: [String: ActivitySource] { Self.sources(in: hub) }
    static func sources(in hub: ConnectorHub) -> [String: ActivitySource] {
        var sources: [String: ActivitySource] = [:]
        let hour = Int(Date().timeIntervalSince1970 / 3600)
        for item in hub.items where item.dreamEnabled && !item.issue && item.readFailure == nil {
            guard item.provider == "feishu" || item.id == "wechat" else { continue }
            sources[item.id] = ActivitySource(sync: item.lastSync, latest: item.wechatLatest,
                                              package: item.wechatPackage?.digest, hour: hour)
        }
        return sources
    }
    private func requests(for sources: [String: ActivitySource]) -> [String: ActivityRequest] {
        guard !preview else { return [:] }
        return Self.activityRequests(sources, records: store.records)
    }
    static func activityRequests(_ sources: [String: ActivitySource], records: [MemoryRecord]) -> [String: ActivityRequest] {
        guard !sources.isEmpty else { return [:] }
        let people = records.filter { $0.category == .people && $0.heatOverride == nil }
        var requests: [String: ActivityRequest] = [:]
        let keys = Set(people.compactMap(\.contactKey))
        if !keys.isEmpty {
            for (id, stamp) in sources where id != "wechat" {
                requests[id] = ActivityRequest(source: stamp, keys: keys, chatNames: [:])
            }
        }
        if let chat = sources["wechat"] {
            var names = [String: String]()
            let byName = Dictionary(grouping: people, by: { WeChatSnapshot.identityLabel($0.contactLabel) })
            for row in people
            where row.usesWeChatFrequency && byName[WeChatSnapshot.identityLabel(row.contactLabel)]?.count == 1 {
                names[row.id.uuidString] = row.contactLabel
            }
            if !names.isEmpty {
                requests["wechat"] = ActivityRequest(source: chat, keys: [], chatNames: names)
            }
        }
        return requests
    }
    @State private var group: PeopleGroup = .friends
    @State private var graph = true
    @State private var selected: UUID?
    @State private var editing: MemoryRecord?
    @State private var detail: MemoryRecord?
    @State private var importing = false
    private var records: [MemoryRecord] {
        preview ? MemoryPreview.records(app.english) : store.records
    }
    private var matchesByGroup: [PeopleGroup: [MemoryRecord]] {
        let index = project == .unchanged ? nil : TopicIndex(records)
        let refinement = TopicRefinement(project: project)
        let matches = records.filter {
            $0.category == .people && (!privateOnly || $0.isPrivate) && refinement.includes($0, index: index)
                && (query.isEmpty || $0.searchText(app.english).localizedCaseInsensitiveContains(query))
        }
        return Dictionary(grouping: matches, by: \.circle)
    }
    private func sortedPeople(_ rows:[MemoryRecord],counts:[String:Int],sample:Bool)->[MemoryRecord] {
        // Compute scores once per row, not twice per comparison. Reading
        // preview inside the comparison also rescans the whole library.
        let scored=rows.map { (row:$0,score:$0.activity(counts,sample:sample).score ?? -1) }
        return scored.sorted {
            if $0.score != $1.score {return $0.score > $1.score}
            if $0.row.activityDate != $1.row.activityDate {return $0.row.activityDate > $1.row.activityDate}
            return $0.row.id.uuidString < $1.row.id.uuidString
        }.map(\.row)
    }
    private var projectFilter: some View {
        let projects = records.filter { $0.category == .projects }.sorted(by: TopicOrder.title.precedes)
        let label: String = {
            switch project {
            case .unchanged: return app.t("关联项目", "Project")
            case .independent: return app.t("未关联项目", "No project")
            case .project(let id): return projects.first { $0.id == id }?.title ?? app.t("关联项目", "Project")
            }
        }()
        return DeskMenu(indicator: true) {
            DeskMenuChoice(app.t("全部", "All"), selected: project == .unchanged) { project = .unchanged }
            DeskMenuChoice(app.t("未关联项目", "No linked project"), selected: project == .independent) {
                project = .independent
            }
            ForEach(projects) { row in
                DeskMenuChoice(row.title, selected: project == .project(row.id)) { project = .project(row.id) }
            }
        } label: {
            Label(label, deskIcon: "folder").lineLimit(1)
        }
        .frame(minWidth: 78, idealWidth: 105, maxWidth: 145)
        .help(label)
        .accessibilityIdentifier("people.byProject")
        .onChange(of: projects.map(\.id)) { _, ids in
            if case .project(let id) = project, !ids.contains(id) { project = .unchanged }
        }
        .onChange(of: project) { _, _ in
            selected = nil
            let groups = matchesByGroup
            if groups[group] == nil, let first = PeopleGroup.allCases.first(where: { groups[$0] != nil }) { group = first }
        }
    }

    private func toolbar(_ matches:[PeopleGroup:[MemoryRecord]])->some View {
        return HStack(spacing: 10) {
            DeskPageTabs(app.t("人物分组", "People group"), selection: $group, PeopleGroup.allCases.map { value in
                .init(value, "\(value.name(app.english))  \(matches[value]?.count ?? 0)")
            })
            .layoutPriority(1)
            .accessibilityIdentifier("people.group")
            if !preview, standaloneSearch == nil {
                Text(app.t("近 30 天 · 联系越多，距离越近", "30 days · More contact, closer to you"))
                    .deskFont(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            if preview {
                if librarySample {
                    Text(app.t("示例", "Sample")).deskFont(.caption).foregroundStyle(.secondary)
                } else {
                    sample
                }
            }
            Spacer(minLength: 2)
            projectFilter
            if let standaloneSearch {
                MemorySearch(text: standaloneSearch, hint: app.t("搜索人物", "Search people"))
                    .frame(minWidth: 135, idealWidth: 210, maxWidth: 250)
            }
            DeskBarButton(graph ? "list.bullet" : "circle.hexagonpath",
                          graph ? app.t("人物列表", "People list") : app.t("关系图", "Network")) {
                graph.toggle()
            }
            if !librarySample {
                DeskMenu(bar: standaloneSearch == nil) {
                    DeskMenuAction {
                        editing = MemoryRecord(title: "", body: "", category: .people, peopleGroup: group)
                    } label: {
                        Label(app.t("添加人物", "Add person"), deskIcon: "person.badge.plus")
                    }
                    DeskMenuAction {
                        importing = true
                    } label: {
                        Label(app.t("导入联系人", "Import contacts"), deskIcon: "square.and.arrow.down")
                    }
                } label: {
                    if standaloneSearch != nil {
                        Label(app.t("添加", "Add"), deskIcon: "person.badge.plus")
                    } else {
                        Image(deskIcon: "person.badge.plus")
                    }
                }.fixedSize()
                    .padding(.horizontal, standaloneSearch != nil ? 10 : 0)
                    .frame(height: 30)
                    .overlay {
                        if standaloneSearch != nil {
                            Capsule().strokeBorder(.primary.opacity(0.13)).allowsHitTesting(false)
                        }
                    }
                    .deskTooltip(app.t("添加人物或导入联系人", "Add or import people"))
                    .accessibilityLabel(app.t("添加人物或导入联系人", "Add or import people"))
            }
        }.padding(.horizontal, 2)
    }

    private var sample: some View {
        Button {
            hideSample = true
        } label: {
            HStack(spacing: 6) {
                Text(app.t("示例", "Sample"))
                Image(deskIcon: "xmark").deskFont(.caption2.weight(.semibold))
            }.deskFont(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                .padding(.horizontal, 10).frame(height: 27)

        }.deskButtonCursors(.plain)
            .help(app.t("关闭虚构示例，查看个人资料", "Exit sample and show your own data"))
            .accessibilityLabel(app.t("退出示例", "Exit sample"))
    }

    private var empty: some View {
        VStack(spacing: 15) {
            Image(deskIcon: "person.2")
                .deskFont(.system(size: 27, weight: .regular))
                .frame(width: 68, height: 68).background(.primary.opacity(0.055), in: Circle())
            Text(app.t("还没有" + group.name(false), "No " + group.name(true).lowercased() + " yet")).deskFont(
                .title3.weight(.semibold))
            Text(app.t("可以添加人物、导入联系人或编辑现有人物的分组。", "Add a person, import contacts or change someone’s group in Edit."))
                .foregroundStyle(.secondary)
            if !store.records.contains(where: { $0.category == .people }) {
                Button(app.t("查看关系示例", "Explore sample")) { hideSample = false }.buttonStyle(QuietPill())
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).modifier(MemoryPanel(radius: 25))
    }

    var body: some View {
        let sources = activitySources
        let refresh = requests(for: sources)
        let counts = activityCache.reduce(into: [String:Int]()) { values, entry in
            let (id, result) = entry
            guard sources[id] == result.request.source,
                  refresh[id] == result.request else { return }
            values.merge(result.counts) { _, fresh in fresh }
        }
        let matches = matchesByGroup
        let matchingPeople=matches[group] ?? []
        let people=sortedPeople(matchingPeople,counts:counts,sample:preview)
        let focused=selected.flatMap{id in matchingPeople.first{$0.id==id}}
        VStack(spacing: 10) {
            toolbar(matches)
            if people.isEmpty && (!query.isEmpty || project != .unchanged) {
                ContentUnavailableView {
                    Label(app.t("没有找到匹配的人物", "No matching people"), deskIcon: "magnifyingglass")
                } description: {
                    Text(app.t("请更换关键词或关联项目筛选。", "Try a different name or project filter."))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if people.isEmpty {
                empty
            } else {
                GeometryReader { proxy in
                    let pane = min(304, max(228, proxy.size.width * 0.305))
                    let paneGap: CGFloat = 14
                    let reserved = focused == nil ? 0 : pane + paneGap
                    ZStack(alignment: .topTrailing) {
                        VStack(spacing: 10) {
                            if graph {
                                PeopleMap(
                                    rows: people, selected: focused?.id, select: { selected = $0 }, preview: preview, managedVisibility: managedVisibility
                                ).id(group)
                            } else {
                                list(counts, people: people, trailing: focused == nil ? DeskInsets.side : paneGap)
                            }
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                            .modifier(PeopleRegion(inset: reserved))
                        if let focused {
                            PeopleProfile(item: focused, all: records, preview: preview, close: { selected = nil }) {
                                value in
                                detail = value
                            } add: {
                                editing = MemoryRecord(title: "", body: "", category: .knowledge, links: [focused.id])
                            }
                            .frame(width: pane, height: proxy.size.height)
                            .id(focused.id)
                            .transition(reduce ? .identity : .move(edge: .trailing).combined(with: .opacity))
                        }
                    }.frame(width: proxy.size.width, height: proxy.size.height, alignment: .topTrailing)
                        .padding(.horizontal, DeskInsets.side)
                        .clipped()
                        .padding(.horizontal, -DeskInsets.side)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task(id: app.searchMemoryID) {
            guard app.memoryCategory == .people, let id = app.searchMemoryID,
                  let row = store.records.first(where: { $0.id == id && $0.category == .people && !$0.isPrivate && !$0.isFrozen })
            else { return }
            group = row.circle
            selected = id
            app.searchMemoryID = nil
        }
        .onChange(of: group) { _, _ in
            if !matchingPeople.contains(where: { $0.id == selected }) { selected = nil }
        }
        .onChange(of: selected == nil ? [] : store.records.map { $0.circle }) { _, _ in
            if let id = selected, !matchingPeople.contains(where: { $0.id == id }) { selected = nil }
        }
        .onChange(of: query) { _, value in if !value.isEmpty { selected = nil } }
        .onChange(of: preview) { _, value in if value { selected = nil } }
        .animation(reduce ? nil : .smooth(duration: 0.25), value: graph)
        .animation(reduce ? nil : .smooth(duration: 0.24), value: preview)
        .animation(reduce ? nil : .smooth(duration: 0.26), value: selected != nil)
        .deskSheet(item: $editing) { draft in
            MemoryEditor(initial: draft, forcePeople: draft.category == .people) { saved in
                if saved.category == .people {
                    group = saved.circle
                    selected = saved.id
                    resetSearch()
                }
            }
        }
        .deskSheet(
            item: $detail,
            onDismiss: {
                if let selected, let person = records.first(where: { $0.id == selected }), person.circle != group {
                    group = person.circle
                }
            }
        ) { value in MemoryDetail(initial: value, preview: preview) }
        .deskSheet(isPresented: $importing) { PeopleImport(group: group) }
        .environment(\.peopleCounts, counts)
        .onChange(of: sources) { _, allowed in
            // Also purge while parked behind a chat. Reauthorizing the same
            // account later cannot resurrect statistics from a revoked grant.
            let valid = activityCache.filter { allowed[$0.key] == $0.value.request.source }
            if valid.count != activityCache.count { activityCache = valid }
        }
        .background {
            ActivityRefresh(managed: managedVisibility, requests: refresh, load: refreshActivity)
        }
    }

    @MainActor private func refreshActivity(_ refresh: [String: ActivityRequest]) async {
        guard !Task.isCancelled else { return }
        let valid = activityCache.filter { refresh[$0.key] == $0.value.request }
        if valid.count != activityCache.count { activityCache = valid }
        let missing = refresh.filter { valid[$0.key] == nil }
        guard !missing.isEmpty else { return }
        let result = await Self.loadActivity(missing, root: ConnectorBridge.home)
        guard !Task.isCancelled, !result.isEmpty, requests(for: activitySources) == refresh else { return }
        activityCache.merge(result) { _, fresh in fresh }
    }

    // Only computed counts cross the view boundary. No message text or images.
    static func loadActivity(_ missing: [String: ActivityRequest], root: URL) async -> [String: ActivityResult] {
        let worker = Task.detached(priority: .utility) {
            var fresh: [String: ActivityResult] = [:]
            for (source, request) in missing {
                guard !Task.isCancelled else { break }
                let counts: [String:Int]?
                if source == "wechat" {
                    counts = try? WeChatSnapshot.recent(root: root, names: request.chatNames, at: Date())
                } else {
                    guard ConnectorAccount(source)?.readable(root) != false else { continue }
                    let folder = root.appendingPathComponent(ConnectorAccount.folder(source))
                    counts = try? PeopleReader.recent(keys: request.keys, root: folder, source: source)
                }
                if let counts {
                    fresh[source] = ActivityResult(request: request, counts: counts)
                }
            }
            return fresh
        }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private func list(_ counts: [String: Int], people: [MemoryRecord], trailing: CGFloat) -> some View {
        // With a profile open, the list ends at the profile rather than under it.
        let extraLeading = DeskInsets.side - trailing
        return DeskScrollView {
            LazyVStack(spacing: 7) {
                ForEach(people) { person in
                    let chosen = selected == person.id
                    Button {
                        selected = chosen ? nil : person.id
                    } label: {
                        HStack(spacing: 12) {
                            MemoryAvatar(row: person, size: 42, tint: PeopleInk.graphite)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(person.personName).deskFont(.system(size: 15, weight: .semibold)).lineLimit(1)
                                Text(person.fields["0"] ?? person.stateName(app.english)).foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if person.isPrivate {
                                Image(deskIcon: "lock.fill").deskFont(.caption).foregroundStyle(.secondary)
                            }
                            ActivityTag(activity: person.activity(counts, sample: preview))
                            Text(person.formattedDate(app.english)).deskFont(.system(size: 12).monospacedDigit()).foregroundStyle(MemoryPalette.muted)
                            Image(deskIcon: "chevron.right").foregroundStyle(.tertiary).imageScale(.small)
                        }.padding(13).contentShape(Rectangle())
                            .background(
                                chosen ? Color.primary.opacity(0.055) : .clear, in: RoundedRectangle(cornerRadius: 16)
                            )
                            .modifier(MemoryPanel(selected: chosen, color: MemoryPalette.person))
                    }.deskButtonCursors(.plain)
                        .modifier(PersonActions(row: person, preview: preview))
                }
            }.padding(3).padding(.leading, extraLeading)
        }
        .deskScrollGutters(trailing)
        .padding(.leading, -extraLeading)
    }
}

private struct PeopleProfile: View {
    @EnvironmentObject var app: JarvisStore
    @Environment(\.peopleCounts) private var counts
    let item: MemoryRecord
    let all: [MemoryRecord]
    let preview: Bool
    let close: () -> Void
    let detail: (MemoryRecord) -> Void
    let add: () -> Void
    var body: some View {
        VStack(spacing: 12) {
            DeskScrollView {
                VStack(spacing: 10) {
                    MemoryAvatar(row: item, size: 60, tint: PeopleInk.graphite).padding(.top, 4)
                        .frame(maxWidth: .infinity)
                        .overlay(alignment: .topTrailing) {
                            ToolGlyph("xmark", app.t("收起详情", "Close details"), action: close)
                        }
                    Text(item.personName).deskFont(.system(size: 19, weight: .semibold)).multilineTextAlignment(.center)
                    if !item.personSubtitle.isEmpty && item.personSubtitle != item.fields["0"] {
                        Text(item.personSubtitle).deskFont(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    if !preview {
                        PersonEditActions(row: item)
                    }
                    Text(item.fields["0"] ?? item.stateName(app.english)).foregroundStyle(.secondary).lineLimit(2)
                    HStack(spacing: 6) {
                        if preview {
                            MemoryChip(title: app.t("示例资料", "Sample profile"), color: .secondary, icon: "sparkles")
                        } else if !item.source.isEmpty {
                            MemoryChip(title: item.source)
                        }
                        if item.isPrivate { MemoryChip(title: app.t("私密", "Private"), icon: "lock.fill") }
                    }
                    Divider().padding(.vertical, 4)
                    let activity = item.activity(counts, sample: preview)
                    HStack {
                        Text(app.t("联系频率", "Activity")).deskFont(.headline)
                        Spacer()
                        ActivityTag(activity: activity)
                    }
                    Text(activity.basis(app.english))
                        .deskFont(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    Divider().padding(.vertical, 4)
                    HStack {
                        Text(app.t("人物笔记", "Notes")).deskFont(.headline)
                        Spacer()
                        Text(item.formattedDate(app.english)).deskFont(.caption).foregroundStyle(.secondary)
                    }
                    Text(item.body.isEmpty ? app.t("暂无笔记", "No notes yet") : item.body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .deskFont(.system(size: 13)).foregroundStyle(.secondary).lineSpacing(4).lineLimit(4)
                    let related = item.related(in: all)
                    HStack {
                        Text(app.t("关联记忆", "Linked memories")).deskFont(.headline)
                        Text(String(related.count)).foregroundStyle(.secondary)
                        Spacer()
                        if !preview {
                            ToolGlyph("plus", app.t("关联新记忆", "Add linked memory"), action: add)
                        }
                    }.padding(.top, 9)
                    if related.isEmpty {
                        Text(app.t("暂无关联", "No links yet")).foregroundStyle(.tertiary).frame(
                            maxWidth: .infinity, alignment: .leading)
                    } else {
                        ForEach(related) { memory in
                            Button {
                                detail(memory)
                            } label: {
                                HStack(spacing: 9) {
                                    MemoryAvatar(
                                        row: memory, size: 28,
                                        tint: memory.category == .people ? PeopleInk.graphite : nil)
                                    Text(memory.title).lineLimit(1)
                                    Spacer()
                                    Image(deskIcon: "chevron.right").imageScale(.small).foregroundStyle(.tertiary)
                                }.contentShape(Rectangle())
                            }.deskButtonCursors(.plain)
                        }
                    }
                }.padding(.horizontal, 2)
            }.deskScrollGutters(18)
            Button {
                detail(item)
            } label: {
                Text(app.t("查看详情", "View details")).frame(maxWidth: .infinity)
            }.buttonStyle(QuietPill()).controlSize(.large)
        }
        .padding(18).modifier(MemoryPanel(radius: 16))
    }
}

/// Drive the map's actual available space with one scalar. During a resize,
/// GeometryReader sees each intermediate proposal rather than just the final size.
struct PeopleRegion: AnimatableModifier {
    var inset: CGFloat
    var animatableData: CGFloat {
        get { inset }
        set { inset = newValue }
    }
    func body(content: Content) -> some View {
        content.padding(.trailing, max(0, inset))
            .transaction { $0.animation = nil }
    }
}

struct PersonRemoval: ViewModifier {
    @EnvironmentObject private var app: JarvisStore
    @EnvironmentObject private var store: MemoryStore
    @AppStorage("jarvis.people.hideSample") private var hideSample = false
    let row: MemoryRecord
    @Binding var confirm: Bool
    func body(content: Content) -> some View {
        content.deskAlert(app.t("将「\(row.title)」移入归档库？", "Archive “\(row.title)”?"),isPresented:$confirm) {
            DeskAlertButton(app.t("取消","Cancel"),role:.cancel) {}
            DeskAlertButton(app.t("移入归档库","Archive"),role:.destructive) {
                guard store.archive(row, app: app) else {
                    app.flash(app.t("人物已变更或无法保存，请核对后重试。","This person changed or could not be removed. Review and retry."))
                    return
                }
                hideSample = true
                app.flash(app.t("已移入归档库","Moved to Archive"))
            }
        } message: {
            Text(app.t("人物卡与关联可在归档库中恢复。原始聊天和通讯录联系人会保留。",
                       "Restore this profile and its links from Archive. Original chats and contacts are unchanged."))
        }
    }
}

struct PersonActions: ViewModifier {
    let row: MemoryRecord
    let preview: Bool
    @EnvironmentObject private var app: JarvisStore
    @State private var edit = false
    @State private var confirmRemoval = false
    @ViewBuilder func body(content: Content) -> some View {
        if preview {
            content
        } else {
            content.deskContextMenu {
                DeskMenuAction(app.t("重命名与分组", "Rename and group"), deskIcon: "pencil") {
                    edit = true
                }
                DeskMenuAction(app.t("移入归档库", "Archive"), deskIcon: "archivebox", role: .destructive) {
                    confirmRemoval = true
                }
            }.deskSheet(isPresented: $edit) { PersonNameEditor(row: row) }
             .modifier(PersonRemoval(row:row,confirm:$confirmRemoval))
        }
    }
}

private struct PersonEditActions: View {
    @EnvironmentObject private var app: JarvisStore
    let row: MemoryRecord
    @State private var edit = false
    @State private var confirmRemoval = false
    var body: some View {
        HStack(spacing: 8) {
            Button { edit = true } label: {
                Label(app.t("重命名与分组", "Rename and group"), deskIcon: "pencil")
            }.buttonStyle(QuietPill(compact:true)).deskFont(.caption)
            Button(role: .destructive) { confirmRemoval = true } label: {
                Image(deskIcon: "archivebox").foregroundStyle(.red)
            }.deskBarControl().help(app.t("移入归档库", "Archive"))
                .accessibilityLabel(app.t("移入归档库", "Archive"))
        }.deskSheet(isPresented: $edit) { PersonNameEditor(row: row) }
         .modifier(PersonRemoval(row:row,confirm:$confirmRemoval))
    }
}

struct PersonNameEditor: View {
    let row: MemoryRecord
    @EnvironmentObject private var store: MemoryStore
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.deskDismiss) private var dismiss
    @State private var name: String
    @State private var group: PeopleGroup
    @State private var error = false
    init(row: MemoryRecord) {
        self.row = row
        _name = State(initialValue: row.title)
        _group = State(initialValue: row.circle)
    }
    var body: some View {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(alignment: .leading, spacing: 16) {
            Label(app.t("重命名与分组", "Rename and group"), deskIcon: "person.crop.circle").deskFont(.title3.bold())
            TextField(app.t("显示名称", "Display name"), text: $name).textFieldStyle(.roundedBorder)
            Picker(app.t("分组", "Group"), selection: $group) {
                ForEach(PeopleGroup.allCases) { Text($0.name(app.english)).tag($0) }
            }.pickerStyle(.segmented)
            Text(
                app.t(
                    "仅修改 Jarvis 中的名字。仍可搜索原名，联系人关联和记录保持不变。",
                    "Only your Jarvis display name changes. Old names stay searchable and contact links are preserved."
                )
            )
            .deskFont(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if error {
                Text(app.t("资料已变化或保存失败，请重新打开。", "Record changed or failed to save. Reopen it and retry."))
                    .foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button(app.t("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(app.t("保存", "Save")) {
                    guard store.matchesSavedLibrary(), var current = store.records.first(where: { $0.id == row.id }),
                        current.category == .people,
                        current.title == row.title, current.circle == row.circle
                    else {
                        error = true
                        return
                    }
                    current.title = value
                    current.peopleGroup = group
                    if store.save(current) { dismiss() } else { error = true }
                }.keyboardShortcut(.defaultAction)
                    .disabled(value.isEmpty || value.count > 120 || (value == row.title && group == row.circle))
            }
        }.padding(DeskSurfaceStyle.contentInset).frame(width: 380)
    }
}
