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

    private var activitySources: [String: ActivitySource] { app.isDemo ? [:] : Self.sources(in: hub) }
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
        return Menu {
            Picker(app.t("关联项目", "Linked project"), selection: $project) {
                Text(app.t("全部", "All")).tag(TaskMembership.unchanged)
                Text(app.t("未关联项目", "No linked project")).tag(TaskMembership.independent)
                ForEach(projects) { row in Text(verbatim: row.title).tag(TaskMembership.project(row.id)) }
            }
        } label: {
            Label(label, systemImage: "folder").lineLimit(1)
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
            HStack(spacing: 3) {
                ForEach(PeopleGroup.allCases) { value in
                    MemorySegment(title: value.name(app.english), count: matches[value]?.count ?? 0, selected: group == value) {
                        group = value
                    }
                }
            }
            .padding(3).background(MemoryPalette.hover, in: .rect(cornerRadius: 10)).fixedSize()
            .accessibilityElement(children: .contain)
            .accessibilityLabel(app.t("人物分组", "People group"))
            .accessibilityIdentifier("people.group")
            if !preview, standaloneSearch == nil {
                Text(app.t("近 30 天 · 联系越多，距离越近", "30 days · More contact, closer to you"))
                    .font(.callout).foregroundStyle(MemoryPalette.muted).lineLimit(1)
            }
            if preview {
                if librarySample {
                    Text(app.t("示例", "Sample")).font(.caption).foregroundStyle(.secondary)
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
            Button {
                graph.toggle()
            } label: {
                Image(systemName: graph ? "list.bullet" : "circle.hexagonpath").frame(width: 32, height: 32)
                    .background(MemoryPalette.soft, in: .rect(cornerRadius: 8))
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(.secondary)
                .help(graph ? app.t("人物列表", "People list") : app.t("关系图", "Network"))
                .accessibilityLabel(graph ? app.t("人物列表", "People list") : app.t("关系图", "Network"))
            if !librarySample {
                Menu {
                    Button {
                        editing = MemoryRecord(title: "", body: "", category: .people, peopleGroup: group)
                    } label: {
                        Label(app.t("添加人物", "Add person"), systemImage: "person.badge.plus")
                    }
                    if !app.isDemo {
                        Button {
                            importing = true
                        } label: {
                            Label(app.t("导入联系人", "Import contacts"), systemImage: "square.and.arrow.down")
                        }
                    }
                } label: {
                    if standaloneSearch != nil {
                        Label(app.t("添加", "Add"), systemImage: "person.badge.plus")
                    } else {
                        Image(systemName: "person.badge.plus").frame(width: 26, height: 28)
                    }
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .padding(.horizontal, standaloneSearch != nil ? 10 : 0)
                    .frame(height: standaloneSearch != nil ? 30 : 28)
                    .overlay {
                        if standaloneSearch != nil {
                            Capsule().strokeBorder(.primary.opacity(0.13)).allowsHitTesting(false)
                        }
                    }
                    .help(app.t("添加人物或导入联系人", "Add or import people"))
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
                Image(systemName: "xmark").font(.caption2.weight(.semibold))
            }.font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                .padding(.horizontal, 10).frame(height: 27)

        }.buttonStyle(.plain)
            .help(app.t("关闭虚构示例，查看个人资料", "Exit sample and show your own data"))
            .accessibilityLabel(app.t("退出示例", "Exit sample"))
    }

    private var empty: some View {
        VStack(spacing: 15) {
            Image(systemName: "person.2")
                .font(.system(size: 27, weight: .regular))
                .frame(width: 68, height: 68).background(.primary.opacity(0.055), in: Circle())
            Text(app.t("还没有" + group.name(false), "No " + group.name(true).lowercased() + " yet")).font(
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
                    Label(app.t("没有找到匹配的人物", "No matching people"), systemImage: "magnifyingglass")
                } description: {
                    Text(app.t("请更换关键词或关联项目筛选。", "Try a different name or project filter."))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if people.isEmpty {
                empty
            } else {
                GeometryReader { proxy in
                    let pane = min(304, max(228, proxy.size.width * 0.305))
                    let reserved = focused == nil ? 0 : pane + 14
                    ZStack(alignment: .topTrailing) {
                        VStack(spacing: 10) {
                            if graph {
                                PeopleMap(
                                    rows: people, selected: focused?.id, select: { selected = $0 }, preview: preview, managedVisibility: managedVisibility
                                ).id(group)
                            } else {
                                list(counts,people:people)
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
                        .clipped()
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
        .sheet(item: $editing) { draft in
            MemoryEditor(initial: draft, forcePeople: draft.category == .people) { saved in
                if saved.category == .people {
                    group = saved.circle
                    selected = saved.id
                    resetSearch()
                }
            }
        }
        .sheet(
            item: $detail,
            onDismiss: {
                if let selected, let person = records.first(where: { $0.id == selected }), person.circle != group {
                    group = person.circle
                }
            }
        ) { value in MemoryDetail(initial: value, preview: preview) }
        .sheet(isPresented: $importing) { PeopleImport(group: group) }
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

    private func list(_ counts: [String: Int], people:[MemoryRecord]) -> some View {
        ScrollView {
            LazyVStack(spacing: 7) {
                ForEach(people) { person in
                    let chosen = selected == person.id
                    Button {
                        selected = chosen ? nil : person.id
                    } label: {
                        HStack(spacing: 12) {
                            MemoryAvatar(row: person, size: 42, tint: PeopleInk.graphite)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(person.personName).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                                Text(person.fields["0"] ?? person.stateName(app.english)).foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if person.isPrivate {
                                Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary)
                            }
                            ActivityTag(activity: person.activity(counts, sample: preview))
                            Text(person.formattedDate(app.english)).font(.system(size: 12).monospacedDigit()).foregroundStyle(MemoryPalette.muted)
                            Image(systemName: "chevron.right").foregroundStyle(.tertiary).imageScale(.small)
                        }.padding(13).contentShape(Rectangle())
                            .background(
                                chosen ? Color.primary.opacity(0.055) : .clear, in: RoundedRectangle(cornerRadius: 16)
                            )
                            .modifier(MemoryPanel(selected: chosen, color: MemoryPalette.person))
                    }.buttonStyle(.plain)
                        .modifier(PersonActions(row: person, preview: preview))
                }
            }.padding(3)
        }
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
            ScrollView {
                VStack(spacing: 10) {
                    MemoryAvatar(row: item, size: 60, tint: PeopleInk.graphite).padding(.top, 4)
                        .frame(maxWidth: .infinity)
                        .overlay(alignment: .topTrailing) {
                            Button(action: close) {
                                Image(systemName: "xmark").frame(width: 22, height: 22)
                                    .background(.primary.opacity(0.06), in: Circle())
                            }
                            .buttonStyle(.plain).help(app.t("收起详情", "Close details"))
                        }
                    Text(item.personName).font(.system(size: 19, weight: .semibold)).multilineTextAlignment(.center)
                    if !item.personSubtitle.isEmpty && item.personSubtitle != item.fields["0"] {
                        Text(item.personSubtitle).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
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
                        Text(app.t("联系频率", "Activity")).font(.headline)
                        Spacer()
                        ActivityTag(activity: activity)
                    }
                    Text(activity.basis(app.english))
                        .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    Divider().padding(.vertical, 4)
                    HStack {
                        Text(app.t("人物笔记", "Notes")).font(.headline)
                        Spacer()
                        Text(item.formattedDate(app.english)).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(item.body.isEmpty ? app.t("暂无笔记", "No notes yet") : item.body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .font(.system(size: 13)).foregroundStyle(.secondary).lineSpacing(4).lineLimit(4)
                    let related = item.related(in: all)
                    HStack {
                        Text(app.t("关联记忆", "Linked memories")).font(.headline)
                        Text(String(related.count)).foregroundStyle(.secondary)
                        Spacer()
                        if !preview {
                            Button(action: add) { Image(systemName: "plus").frame(width: 22, height: 22) }
                                .buttonStyle(.plain).foregroundStyle(app.accent).help(
                                    app.t("关联新记忆", "Add linked memory"))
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
                                    Image(systemName: "chevron.right").imageScale(.small).foregroundStyle(.tertiary)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }.padding(.horizontal, 2)
            }.scrollIndicators(.hidden)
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
        content.alert(app.t("将「\(row.title)」移入归档库？", "Archive “\(row.title)”?"),isPresented:$confirm) {
            Button(app.t("取消","Cancel"),role:.cancel) {}
            Button(app.t("移入归档库","Archive"),role:.destructive) {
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
            content.contextMenu {
                Button {
                    edit = true
                } label: {
                    Label(app.t("重命名与分组", "Rename and group"), systemImage: "pencil")
                }
                Button(role:.destructive) { confirmRemoval = true } label: {
                    Label(app.t("删除人物","Delete person"),systemImage:"trash")
                }
            }.sheet(isPresented: $edit) { PersonNameEditor(row: row) }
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
                Label(app.t("重命名与分组", "Rename and group"), systemImage: "pencil")
            }.buttonStyle(QuietPill(compact:true)).font(.caption)
            Button(role: .destructive) { confirmRemoval = true } label: {
                Image(systemName:"trash").foregroundStyle(.red).frame(width:26,height:26)
                    .background(.red.opacity(0.08),in:Circle())
            }.buttonStyle(.plain).help(app.t("删除人物","Delete person"))
                .accessibilityLabel(app.t("删除人物","Delete person"))
        }.sheet(isPresented: $edit) { PersonNameEditor(row: row) }
         .modifier(PersonRemoval(row:row,confirm:$confirmRemoval))
    }
}

struct PersonNameEditor: View {
    let row: MemoryRecord
    @EnvironmentObject private var store: MemoryStore
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.dismiss) private var dismiss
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
            Label(app.t("重命名与分组", "Rename and group"), systemImage: "person.crop.circle").font(.title3.bold())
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
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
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
        }.padding(24).frame(width: 380)
    }
}
