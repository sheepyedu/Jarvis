import JarvisMobileCore
import SwiftUI

private extension MobileMemoryCategory {
    var artwork: MemoryArtwork {
        switch self {
        case .people: .people
        case .projects: .projects
        case .tasks: .tasks
        case .knowledge: .knowledge
        }
    }
}

struct MobileMemoryView: View {
    @Environment(MobileAppStore.self) private var app
    @ScaledMetric(relativeTo: .headline) private var rowIconSize: CGFloat = 24
    @State private var query = ""
    @State private var selection: Category?
    @State private var edit: MobileMemory?
    @State private var creating = false
    private var results: [MobileMemory] {
        app.data.memories.filter { item in
            if let selection { return selection == item.category }
            return query.isEmpty || (item.title + " " + item.previewText).localizedCaseInsensitiveContains(query)
        }.sorted { a, b in a.pinned != b.pinned ? a.pinned : a.updated > b.updated }
    }
    var body: some View {
        VStack(spacing: 0) {
            if let category = selection {
                HStack(spacing: 10) {
                    Button {
                        withAnimation(.glide) {
                            selection = nil
                            query = ""
                        }
                    } label: {
                        Label(app.t("全部", "All"), systemImage: "chevron.backward")
                            .font(.body.weight(.semibold)).labelStyle(.titleAndIcon)
                    }
                    .actionStyle().accessibilityLabel(app.t("返回全部记忆", "Back to all memories"))
                    .accessibilityIdentifier("memory.back")
                    Spacer(minLength: 0)
                    Text(category.name(app.english)).font(.title2.bold()).lineLimit(1).minimumScaleFactor(0.78)
                    Spacer(minLength: 0)
                    addMemory
                }.padding(.horizontal, 17).padding(.vertical, 7)
            } else {
                PageTitle(title: app.t("记忆", "Memory")) { addMemory }
            }
            ScrollPage {
                if selection == nil {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField(app.t("搜索记忆", "Search memory"), text: $query).accessibilityIdentifier("memory.search")
                        if !query.isEmpty { GlyphButton("xmark.circle.fill", app.t("清除", "Clear")) { query = "" } }
                    }.field().tourTarget(6)
                }
                if selection == nil && query.isEmpty {
                    let counts = Dictionary(grouping: app.data.memories, by: \.category).mapValues(\.count)
                    categoryButton(.people, counts[.people, default: 0])
                    HStack(spacing: 12) {
                        categoryButton(.projects, counts[.projects, default: 0])
                        categoryButton(.tasks, counts[.tasks, default: 0])
                    }
                    categoryButton(.knowledge, counts[.knowledge, default: 0])
                    Text(app.t("最近更新", "Recently updated")).font(.headline).padding(.leading, 4).padding(.top, 3)
                } else if selection == .people {
                    peopleButton
                }
                if results.isEmpty {
                    EmptyHint(selection == nil
                        ? app.t("没有匹配的记忆。", "No matching memories.")
                        : app.t("该分类暂无记忆。", "No memories in this category yet."))
                }
                ForEach(results) { row in
                    HStack(alignment: .top) {
                        Button {
                            guard !app.queue.showingPreview else {
                                app.notify(app.t("连接 Mac 并同步后即可编辑。", "Connect and sync with your Mac to edit."))
                                return
                            }
                            edit = row
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    row.category.artwork.frame(width: rowIconSize, height: rowIconSize)
                                    Text(row.title).font(.headline)
                                    if row.pinned {
                                        Image("kubai-symbol-pin-tilt-filled").font(.caption).foregroundStyle(.secondary)
                                            .accessibilityLabel(app.t("已置顶", "Pinned"))
                                    }
                                }
                                if !row.previewText.isEmpty {
                                    Text(row.previewText).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                                }
                                Text(row.stateName(app.english)).pill(row.category.color)
                            }.frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading)
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        if !app.queue.showingPreview {
                            Menu {
                                Button(app.t("编辑", "Edit"), systemImage: "pencil") { edit = row }
                                Button {
                                    organize(row, row.pinned ? "unpin" : "pin")
                                } label: {
                                    Label(row.pinned ? app.t("取消置顶", "Unpin") : app.t("置顶", "Pin"),
                                          image: row.pinned ? "kubai-symbol-pin-off" : "kubai-symbol-pin-tilt")
                                }
                                Button(app.t("冻结", "Freeze"), systemImage: "snowflake") { organize(row, "freeze") }
                                Button(app.t("归档", "Archive"), systemImage: "archivebox") { organize(row, "archive") }
                            } label: {
                                Image(systemName: "ellipsis").hitArea()
                            }.accessibilityLabel(app.t("整理记忆", "Organize memory") + " · " + row.title)
                                .accessibilityIdentifier("memory.actions." + row.id)
                        }
                    }.tile()
                }
            }
        }
        .onChange(of: app.tour) { _, step in
            if step == 6 {
                selection = nil
                query = ""
            }
        }
        .sheet(item: $edit) { row in MemoryEditor(record: row).jarvisSheet() }
        .sheet(isPresented: $creating) {
            MemoryEditor(record: .init(title: "", category: selection ?? .knowledge), new: true).jarvisSheet()
        }
    }
    private var addMemory: some View {
        GlyphButton("plus", app.t("新建记忆", "Add memory"), floating: true) { creating = true }
            .foregroundStyle(app.accent).tourTarget(9)
    }
    private func categoryIcon(_ category: Category) -> some View {
        category.artwork.frame(width: 39, height: 39)
    }
    private func categoryButton(_ category: Category, _ count: Int) -> some View {
        Button {
            withAnimation(.glide) { selection = category }
        } label: {
            if category == .people || category == .knowledge {
                HStack(spacing: 12) {
                    categoryIcon(category)
                    Text(category.name(app.english)).font(.headline)
                    Text("\(count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    Spacer()
                    if category == .people { peopleAvatars }
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }.tile(padding: 15)
            } else {
                categoryCard(category, count)
            }
        }.buttonStyle(.plain)
            .accessibilityLabel(category.name(app.english))
            .accessibilityValue(String(count))
            .accessibilityIdentifier("memory.category." + category.rawValue)
    }
    private func categoryCard(_ category: Category, _ count: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                categoryIcon(category)
                Spacer()
                Text("\(count)").font(.system(.callout, design: .rounded, weight: .semibold)).foregroundStyle(.secondary)
            }
            HStack {
                Text(category.name(app.english)).font(.headline)
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
        }.tile(padding: 15)
    }
    private var peopleAvatars: some View {
        HStack(spacing: -7) {
            ForEach(app.data.memories.filter { $0.category == .people }.prefix(3)) { person in
                InitialBadge(person: person, size: 32)
            }
        }.accessibilityHidden(true)
    }
    private var peopleButton: some View {
        Button {
            app.panel = .people
        } label: {
            HStack(spacing: 12) {
                BriefingGlyph(symbol: "point.3.connected.trianglepath.dotted", color: .indigo)
                Text(app.t("人物关系", "People map")).font(.headline)
                Spacer()
                peopleAvatars
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }.tile(padding: 15)
        }.buttonStyle(.plain).accessibilityIdentifier("memory.map")
    }
    private func organize(_ row: MobileMemory, _ action: String) {
        app.submit("memory.organize", ["action": .string(action), "ids": [.string(row.id)]])
    }
}

struct MemoryEditor: View {
    @Environment(MobileAppStore.self) private var app
    @Environment(\.dismiss) private var dismiss
    let record: MobileMemory
    var new = false
    @State private var row: MobileMemory
    init(record: MobileMemory, new: Bool = false) {
        self.record = record
        self.new = new
        _row = State(initialValue: record)
    }
    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(new ? app.t("新建记忆", "New memory") : app.t("编辑记忆", "Edit memory"))
            Form {
                TextField(app.t("标题", "Title"), text: $row.title, axis: .vertical)
                TextField(app.t("内容", "Notes"), text: $row.body, axis: .vertical).lineLimit(3...12)
                Picker(app.t("分类", "Category"), selection: $row.category) {
                    ForEach(Category.allCases) { c in Text(c.name(app.english)).tag(c) }
                }.onChange(of: row.category) { _, _ in
                    row.state = 0
                    row.fields = [:]
                }
                if row.category == .people {
                    Picker(app.t("人物分组", "People group"), selection: Binding(
                        get: { row.circle }, set: { row.peopleGroup = $0 }
                    )) {
                        ForEach(MobilePeopleGroup.allCases) { group in Text(group.name(app.english)).tag(group) }
                    }
                }
                Picker(app.t("状态", "State"), selection: $row.state) {
                    ForEach(row.category.states.indices, id: \.self) { i in
                        let label = row.category.states[i]
                        Text(app.t(label.0, label.1)).tag(i)
                    }
                }
                Section(app.t("补充信息", "Details")) {
                    ForEach(row.category.prompts.indices, id: \.self) { i in
                        let p = row.category.prompts[i]
                        TextField(
                            app.t(p.0, p.1),
                            text: Binding(get: { row.fields[String(i)] ?? "" }, set: { row.fields[String(i)] = $0 }),
                            axis: .vertical)
                    }
                }
            }.scrollContentBackground(.hidden).background(Color.paper)
            Button {
                save()
            } label: {
                Label(app.t("保存记忆", "Save memory"), systemImage: "checkmark")
            }.actionStyle(.approve)
            .disabled(row.title.clean.isEmpty || (!new && app.queue.showingPreview)).padding()
        }
    }
    private func save() {
        guard !row.title.clean.isEmpty, new || !app.queue.showingPreview else { return }
        var patch: MobileBody = [:]
        if new || row.title != record.title { patch["title"] = .string(row.title.clean) }
        if new || row.body != record.body { patch["body"] = .string(row.body) }
        if new || row.category != record.category { patch["category"] = .string(row.category.rawValue) }
        if row.category == .people && (new || row.circle != record.circle || record.category != .people) {
            patch["people_group"] = .string(row.circle.rawValue)
        }
        if new || row.state != record.state { patch["state"] = .int(row.state) }
        if new || row.fields != record.fields { patch["fields"] = .object(row.fields.mapValues(JSONValue.string)) }
        if patch.isEmpty {
            dismiss()
            return
        }
        let body: MobileBody = new ? patch : ["memory_id": .string(row.id), "patch": .object(patch)]
        if app.submit(new ? "memory.create" : "memory.update", body, rev: new ? nil : record.rev) != nil { dismiss() }
    }
}

private struct InitialBadge: View {
    let person: MobileMemory
    let size: CGFloat
    var body: some View {
        let hue = Double(person.title.utf8.reduce(0) { $0 + Int($1) } % 130 + 170) / 360
        let color = Color(hue: hue, saturation: 0.53, brightness: 0.78)
        Text(String(person.title.prefix(1))).font(.system(size: size * 0.40, weight: .semibold, design: .rounded))
            .foregroundStyle(.white).frame(width: size, height: size)
            .background(color.gradient, in: Circle()).overlay(Circle().strokeBorder(Color.paper, lineWidth: 2))
    }
}
