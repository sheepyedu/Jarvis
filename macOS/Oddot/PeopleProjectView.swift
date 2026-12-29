import SwiftUI

struct PeopleProjectView: View {
    @EnvironmentObject private var app: OddotStore
    let index: PeopleProjectIndex
    let query: String
    let selected: UUID?
    let select: (UUID?) -> Void
    @State private var selection: [UUID]?
    @State private var choosing = false
    @State private var filter = ""

    var body: some View {
        let comparison = index.comparison(selection)
        let ids = comparison.projects.map(\.id)
        GeometryReader { proxy in
            let rail = proxy.size.width >= 660 && proxy.size.height >= 290
            let railWidth = min(256, max(208, proxy.size.width * 0.26))
            HStack(alignment: .top, spacing: 12) {
                if rail && !index.projects.isEmpty {
                    overview(ids).frame(width: railWidth)
                }
                VStack(spacing: 8) {
                    if !rail && !index.projects.isEmpty {
                        HStack {
                            Button { choosing.toggle() } label: {
                                Label(app.t("选择项目", "Choose projects"), systemImage: "square.stack")
                            }
                            .buttonStyle(QuietPill(compact: true))
                            .accessibilityIdentifier("people.projects.choose")
                            .popover(isPresented: $choosing) {
                                overview(ids).frame(width: 280, height: min(420, max(260, proxy.size.height)))
                            }
                            Spacer(minLength: 4)
                            Text(app.t("已选 \(ids.count) 项", "\(ids.count) selected"))
                                .font(.callout).foregroundStyle(Aizuri.secondary)
                        }
                    }
                    // A transient search miss must not erase a manual selection.
                    if !query.isEmpty && comparison.members.isEmpty && !index.people.isEmpty {
                        Button(app.t("查看所选范围外的匹配人物", "Show matches outside this selection")) {
                            selection = nil
                        }.buttonStyle(.borderless)
                    }
                    PeopleProjectMembers(comparison: comparison, searching: !query.isEmpty,
                                         noProjects: index.projects.isEmpty, selected: selected, select: select)
                        .id(ids)
                }
            }
            .onChange(of: rail) { _, _ in choosing = false }
        }
        .onChange(of: ids) { _, ids in
            // A project may disappear, be frozen or become private while open.
            if let selection, selection != ids { self.selection = ids.isEmpty ? nil : ids }
            if selected != nil { select(nil) }
        }
    }

    private func overview(_ ids: [UUID]) -> some View {
        let term = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = index.projects.filter { term.isEmpty || $0.title.localizedCaseInsensitiveContains(term) }
        let chosen = Set(ids)
        let all = shown.allSatisfy { chosen.contains($0.id) }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(app.t("项目总览", "Projects")).font(.headline).accessibilityAddTraits(.isHeader)
                Text("\(ids.count)/\(index.projects.count)").font(.callout).monospacedDigit()
                    .foregroundStyle(Aizuri.secondary)
                    .accessibilityLabel(app.t("已选 \(ids.count) 个项目", "\(ids.count) projects selected"))
                Spacer(minLength: 0)
                if shown.count > 1 {
                    let label = all ? app.t("取消选择所示项目", "Deselect visible projects")
                        : app.t("全选所示项目", "Select visible projects")
                    Button {
                        let visible = shown.map(\.id)
                        if all {
                            let removing = Set(visible)
                            selection = ids.filter { !removing.contains($0) }
                        } else {
                            selection = ids + visible.filter { !chosen.contains($0) }
                        }
                    } label: {
                        Image(systemName: all ? "minus.square" : "checkmark.square")
                            .frame(width: 24, height: 24).contentShape(Rectangle())
                    }.buttonStyle(.plain).help(label).accessibilityLabel(label)
                }
            }
            MemorySearch(text: $filter, hint: app.t("筛选项目", "Find a project"))
                .accessibilityIdentifier("people.projects.search")
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(shown) { project in
                        let checked = chosen.contains(project.id)
                        projectButton(project.title, count: project.count, chosen: checked, isPrivate: project.isPrivate) {
                            selection = checked ? ids.filter { $0 != project.id } : ids + [project.id]
                        }
                        .accessibilityIdentifier("people.projects.project.\(project.id)")
                    }
                    if shown.isEmpty {
                        Text(app.t("没有匹配的项目", "No matching projects"))
                            .foregroundStyle(Aizuri.secondary).padding(.vertical, 8)
                    }
                }.padding(2)
            }
            Divider()
            projectButton(app.t("未关联项目", "Unlinked"), count: index.unlinked.count, chosen: ids.isEmpty) {
                selection = []
            }
            Text(index.includesPrivate
                 ? app.t("已包含私密记忆，仅在本机显示。离开项目视图后自动隐藏。", "Includes private memories on this Mac. They hide when you leave this view.")
                 : app.t("可多选。统计直接或通过任务关联的成员。私密记忆默认隐藏。", "Select projects to compare direct and task links. Private memories are hidden by default."))
                .font(.caption).foregroundStyle(Aizuri.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(12).modifier(MemoryPanel(radius: Aizuri.paneRadius))
    }

    private func projectButton(_ title: String, count: Int, chosen: Bool, isPrivate: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: chosen ? "checkmark.square.fill" : "square")
                    .foregroundStyle(chosen ? Aizuri.accent : Aizuri.caption)
                Text(title).fontWeight(chosen ? .semibold : .regular)
                    .multilineTextAlignment(.leading).lineLimit(2).truncationMode(.middle)
                if isPrivate { Image(systemName: "lock.fill").font(.caption).foregroundStyle(Aizuri.secondary) }
                Spacer(minLength: 2)
                Text(String(count)).monospacedDigit().foregroundStyle(Aizuri.secondary).fixedSize()
            }
            .padding(9).frame(maxWidth: .infinity, alignment: .leading)
            .background(chosen ? Aizuri.well : .clear, in: .rect(cornerRadius: Aizuri.smallRadius))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(title)
        .accessibilityLabel((isPrivate ? app.t("私密 · ", "Private · ") : "") + title)
        .accessibilityValue(app.t("\(count) 人", count == 1 ? "1 member" : "\(count) members"))
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

private struct PeopleProjectMembers: View {
    @EnvironmentObject private var app: OddotStore
    let comparison: PeopleProjectComparison
    let searching: Bool
    let noProjects: Bool
    let selected: UUID?
    let select: (UUID?) -> Void
    @State private var region: [Int]?
    private var projects: [PeopleProjectIndex.Project] { comparison.projects }

    var body: some View {
        GeometryReader { proxy in
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if projects.count > 3 && !comparison.members.isEmpty {
                            combinations
                        } else {
                            if projects.count == 2 || projects.count == 3 {
                                diagram(width: proxy.size.width - 8)
                            }
                            memberList
                        }
                    }
                    .padding(4)
                }
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: region) { _, next in
                    guard projects.count <= 3, next != nil else { return }
                    if proxy.size.height < 390 || proxy.size.width < 408 {
                        reader.scrollTo("people.projects.heading", anchor: .center)
                    }
                }
            }
        }
        .onChange(of: comparison.members.map(\.id)) { _, ids in
            if let selected, !ids.contains(selected) { select(nil) }
            if let region, comparison.regions[region] == nil { self.region = nil }
        }
        .onChange(of: selected.flatMap { comparison.membership[$0] }) { _, next in
            if selected != nil, let region, region != next { select(nil) }
        }
    }

    @ViewBuilder private var memberList: some View {
        let people = region.map { comparison.regions[$0] ?? [] }
            ?? comparison.orderedRegions.flatMap { comparison.regions[$0] ?? [] }
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(heading).font(.headline).accessibilityAddTraits(.isHeader)
                .lineLimit(2).truncationMode(.middle).help(heading)
            Text(String(people.count)).monospacedDigit().foregroundStyle(Aizuri.secondary)
            Spacer(minLength: 0)
            if region != nil {
                Button(app.t("显示全部", "Show all")) { choose(nil) }
                    .buttonStyle(.borderless).fixedSize()
            }
        }.id("people.projects.heading")
        if noProjects && !people.isEmpty {
            Text(app.t("还没有可显示的项目。关联项目或项目任务后，就能在这里查看成员交集。",
                       "No visible projects yet. Link people to projects or their tasks to compare members."))
                .font(.callout).foregroundStyle(Aizuri.secondary)
        }
        if people.isEmpty { empty } else { members(people) }
    }

    private var heading: String {
        if let region {
            let name = comparison.title(region)
            return app.t("仅 \(name)", "Only \(name)")
        }
        if projects.isEmpty { return app.t("未关联项目", "Unlinked people") }
        if projects.count == 1 { return projects[0].title }
        return app.t("全部成员", "All members")
    }

    private var empty: some View {
        let message: String
        if region != nil {
            message = app.t("这个区域暂无成员", "No members in this region")
        } else if searching {
            message = app.t("没有匹配的人物", "No matching people")
        } else if projects.isEmpty && !noProjects {
            message = app.t("没有未关联项目的人物", "No unlinked people")
        } else {
            message = app.t("暂无成员。在记忆中关联人物和项目，或将两者关联到同一任务。",
                            "No members yet. Link a person to a project or connect both to the same task.")
        }
        return Text(message).foregroundStyle(Aizuri.secondary)
            .multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(24)
            .modifier(MemoryPanel())
    }

    private func choose(_ next: [Int]?) {
        region = region == next ? nil : next
        if selected != nil { select(nil) }
    }

    private func diagram(width: CGFloat) -> some View {
        let horizontal = width >= 400
        let layout = horizontal ? AnyLayout(HStackLayout(spacing: 18)) : AnyLayout(VStackLayout(spacing: 10))
        let side = min(278, max(220, horizontal ? width * 0.51 : width - 28))
        return layout {
            PeopleProjectDiagram(comparison: comparison, active: region, width: side) { choose($0) }
            VStack(alignment: .leading, spacing: 9) {
                ForEach(projects.indices, id: \.self) { i in
                    HStack(spacing: 8) {
                        Text(PeopleProjectDiagram.letters[i]).font(.caption.bold())
                            .foregroundStyle(Aizuri.onAction).frame(width: 21, height: 21)
                            .background(PeopleProjectDiagram.inks[i], in: Circle())
                        Text(projects[i].title).fontWeight(.medium).lineLimit(2).truncationMode(.middle)
                            .help(projects[i].title)
                        Spacer(minLength: 0)
                        Text(String(projects[i].count)).monospacedDigit().foregroundStyle(Aizuri.secondary)
                    }.accessibilityElement(children: .combine)
                }
                Text(app.t("点击区域查看成员。只比较所选项目，每人计入一个区域。",
                           "Select a region to see its members. Each person counts once across the selected projects."))
                    .font(.caption).foregroundStyle(Aizuri.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12).frame(maxWidth: .infinity)
        .modifier(MemoryPanel(radius: Aizuri.paneRadius))
    }

    /// Four or more sets: display the exact, occupied subsets with a common
    /// count scale and expand each one in place, even with hundreds of sets.
    @ViewBuilder private var combinations: some View {
        let regions = comparison.orderedRegions
        let peak = comparison.regions.values.map(\.count).max() ?? 1
        let common = comparison.regions[Array(projects.indices)]?.count ?? 0
        let total = comparison.members.count == 1 ? "1 person" : "\(comparison.members.count) people"
        Text(app.t("\(projects.count) 个项目 · \(comparison.members.count) 人 · 共同成员 \(common) 人",
                   "\(projects.count) projects · \(total) · \(common) in all"))
            .font(.headline).accessibilityAddTraits(.isHeader)
        Text(app.t("按所选项目的实际组合分组，每人只出现一次。点击组合查看成员。",
                   "Each person appears in one exact combination of selected projects. Choose a row to see members."))
            .font(.callout).foregroundStyle(Aizuri.secondary).fixedSize(horizontal: false, vertical: true)
        ForEach(regions, id: \.self) { key in
            let rows = comparison.regions[key] ?? []
            let expanded = region == key
            let title = comparison.title(key)
            Button { choose(key) } label: {
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.caption)
                        Text(title).multilineTextAlignment(.leading).lineLimit(expanded ? nil : 2)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 2)
                        Text(String(rows.count)).monospacedDigit().fixedSize()
                    }
                    GeometryReader { bar in
                        Capsule().fill(expanded ? Aizuri.accent : Aizuri.jade)
                            .frame(width: bar.size.width * CGFloat(rows.count) / CGFloat(peak))
                    }
                    .frame(height: 4).background(Aizuri.well, in: Capsule()).accessibilityHidden(true)
                }
                .padding(12).contentShape(Rectangle()).modifier(MemoryPanel(selected: expanded))
            }
            .buttonStyle(.plain).help(title)
            .accessibilityLabel(title)
            .accessibilityValue(app.t("\(rows.count) 人", rows.count == 1 ? "1 member" : "\(rows.count) members"))
            .accessibilityHint(expanded ? app.t("收起成员", "Hide members") : app.t("显示成员", "Show members"))
            .accessibilityAddTraits(expanded ? .isSelected : [])
            if expanded { members(rows) }
        }
    }

    private func members(_ people: [MemoryRecord]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 174), spacing: 8)], spacing: 8) {
            ForEach(people) { person in
                let chosen = person.id == selected
                let keys = comparison.membership[person.id] ?? []
                let subtitle = keys.isEmpty ? person.circle.name(app.english) : comparison.title(keys)
                let evidence = keys.map { i in
                    let project = projects[i]
                    if case .task(let task) = project.links[person.id] {
                        return app.t("\(project.title) · 任务「\(task)」", "\(project.title) via task “\(task)”")
                    }
                    return app.t("\(project.title) · 直接关联", "\(project.title) · Direct link")
                }.joined(separator: "\n")
                Button { select(chosen ? nil : person.id) } label: {
                    HStack(spacing: 9) {
                        MemoryAvatar(row: person, size: 34, tint: PeopleInk.graphite)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(person.personName).fontWeight(.semibold)
                            ViewThatFits(in: .horizontal) {
                                Text(subtitle).fixedSize()
                                if projects.count == 2 || projects.count == 3 {
                                    Text(keys.map { PeopleProjectDiagram.letters[$0] }.joined(separator: " ∩ "))
                                } else {
                                    Text(subtitle)
                                }
                            }.font(.caption).foregroundStyle(Aizuri.secondary)
                        }.lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                        Image(systemName: person.isPrivate ? "lock.fill" : "chevron.right").font(.caption).foregroundStyle(Aizuri.caption)
                    }
                    .padding(10).contentShape(Rectangle()).modifier(MemoryPanel(selected: chosen))
                }
                .buttonStyle(.plain)
                .help(evidence.isEmpty ? person.title : person.title + "\n" + evidence)
                .accessibilityLabel((person.isPrivate ? app.t("私密 · ", "Private · ") : "") + person.title)
                .accessibilityValue(evidence.isEmpty ? subtitle : evidence)
                .accessibilityHint(chosen ? app.t("收起详情", "Close details") : app.t("查看人物详情", "Show profile"))
                .accessibilityAddTraits(chosen ? .isSelected : [])
                .accessibilityIdentifier("people.projects.member.\(person.id)")
            }
        }
    }
}
