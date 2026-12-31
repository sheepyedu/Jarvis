import SwiftUI

/// Sheet listing archived (frozen) memories with search, category filter, and one-click restore.
struct MemoryArchiveSheet: View {
    @EnvironmentObject private var app: JarvisStore
    @EnvironmentObject private var store: MemoryStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    @State private var deleting: MemoryRecord?
    @State private var query = ""
    @State private var selectedCategory: MemoryCategory?

    private var frozenRecords: [MemoryRecord] {
        store.allRecords
            .filter { $0.isFrozen && $0.source != "[revoked]" }
            .sorted { ($0.frozenAt ?? $0.updated) > ($1.frozenAt ?? $1.updated) }
    }

    private var availableCategories: [MemoryCategory] {
        let present = Set(frozenRecords.map(\.category))
        return MemoryCategory.allCases.filter { present.contains($0) }
    }

    private var filtered: [MemoryRecord] {
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return frozenRecords.filter { row in
            (selectedCategory == nil || row.category == selectedCategory)
                && (key.isEmpty || row.searchText(app.english).localizedCaseInsensitiveContains(key))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                SheetHeading(
                    app.t("归档库", "Archive"),
                    "archivebox.fill",
                    tone: .secondary,
                    detail: app.t(
                        "已归档的记忆不会参与日常整理与检索，可随时恢复至活跃记忆库。",
                        "Archived memories stay out of daily organizing and retrieval. Restore any entry anytime."
                    )
                )
                Spacer(minLength: 12)
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .background(Color.primary.opacity(0.06), in: Circle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel(app.t("关闭", "Close"))
            }

            if !frozenRecords.isEmpty {
                HStack(spacing: 10) {
                    MemorySearch(
                        text: $query,
                        hint: app.t("搜索已归档记忆", "Search archived memories")
                    )
                    .frame(maxWidth: .infinity)

                    if availableCategories.count > 1 {
                        Menu {
                            Button {
                                selectedCategory = nil
                            } label: {
                                if selectedCategory == nil {
                                    Label(app.t("全部分类", "All categories"), systemImage: "checkmark")
                                } else {
                                    Text(app.t("全部分类", "All categories"))
                                }
                            }
                            Divider()
                            ForEach(availableCategories) { category in
                                Button {
                                    selectedCategory = category
                                } label: {
                                    let title = categoryLabel(category)
                                    if selectedCategory == category {
                                        Label(title, systemImage: "checkmark")
                                    } else {
                                        Text(title)
                                    }
                                }
                            }
                        } label: {
                            Label(
                                selectedCategory.map(categoryLabel) ?? app.t("全部分类", "All"),
                                systemImage: "line.3.horizontal.decrease.circle"
                            )
                            .font(.callout)
                        }
                        .fixedSize()
                    }
                }
            }

            Divider().opacity(0.6)

            if frozenRecords.isEmpty {
                ContentUnavailableView {
                    Label(app.t("归档库为空", "Archive is empty"), systemImage: "archivebox")
                } description: {
                    Text(
                        app.t(
                            "被归档或冻结的历史记忆会集中保存在这里。",
                            "Frozen and archived memories will be kept here safely."
                        )
                    )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filtered.isEmpty {
                ContentUnavailableView {
                    Label(app.t("没有匹配的归档记忆", "No matching archived memories"), systemImage: "magnifyingglass")
                } actions: {
                    Button(app.t("清除筛选", "Clear filters")) {
                        query = ""
                        selectedCategory = nil
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(filtered) { row in
                            archiveRow(row)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .scrollBounceBehavior(.basedOnSize)
            }

            HStack {
                Text(
                    app.t(
                        "共 \(frozenRecords.count) 条归档记忆",
                        frozenRecords.count == 1 ? "1 archived memory" : "\(frozenRecords.count) archived memories"
                    )
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                Spacer()
                Button(app.t("完成", "Done")) { dismiss() }
                    .buttonStyle(QuietPill(compact: true))
            }
        }
        .padding(22)
        .sheetBounds(width: 600, height: 520)
        .sheetTint(.secondary)
        .alert(app.t("彻底删除这条记忆？", "Permanently delete memory?"),
               isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { row in
            Button(app.t("取消", "Cancel"), role: .cancel) {}
            Button(app.t("彻底删除", "Delete permanently"), role: .destructive) {
                do {
                    try DreamTransaction.deleteArchived(row, app: app, library: store)
                    app.flash(app.t("记忆已彻底删除", "Memory deleted permanently"))
                } catch {
                    app.flash(app.t("记忆已变更或无法删除。", "Memory changed or could not be deleted."))
                }
            }
        } message: { row in
            Text(app.t("将永久删除「\(row.title)」及其关联，无法恢复。原始资料不受影响。",
                       "Permanently delete “\(row.title)” and its links. This cannot be undone. Source files are unchanged."))
        }
    }

    private func archiveRow(_ row: MemoryRecord) -> some View {
        let tint = row.category.illustrationTint
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(row.title)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                    if row.isPrivate {
                        Image(systemName: "lock.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                if !row.previewText.isEmpty {
                    Text(row.previewText)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                HStack(spacing: 7) {
                    MemoryChip(title: categoryLabel(row.category), color: tint, icon: row.category.icon)
                    if let frozenAt = row.frozenAt {
                        Text(
                            app.t("归档于 ", "Archived ")
                                + frozenAt.formatted(
                                    Date.FormatStyle().year().month(.twoDigits).day(.twoDigits).locale(app.locale)
                                )
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    let sourceName = MemoryStore.sourceDisplayName(row.source, english: app.english)
                    if !sourceName.isEmpty {
                        Text("·").foregroundStyle(.tertiary)
                        Text(sourceName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(role: .destructive) { deleting = row } label: {
                Label(app.t("彻底删除", "Delete permanently"), systemImage: "trash")
                    .labelStyle(.iconOnly).frame(width: 24, height: 24)
            }
            .buttonStyle(.borderless)
            .help(app.t("彻底删除", "Delete permanently"))
            Button {
                restore(row)
            } label: {
                Label(app.t("恢复至活跃库", "Restore"), systemImage: "arrow.uturn.backward")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(QuietPill(compact: true))
            .fixedSize()
        }
        .padding(14)
        .background(
            Color(nsColor: .controlBackgroundColor).opacity(scheme == .dark ? 0.55 : 0.85),
            in: shape
        )
        .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
    }

    private func categoryLabel(_ category: MemoryCategory) -> String {
        if category == .tasks { return app.t("待办任务", "Tasks") }
        return category.name(app.english)
    }

    private func restore(_ row: MemoryRecord) {
        guard row.isFrozen, store.allRecords.contains(row), !DreamTransaction.hasPending(home: app.home) else {
            app.flash(app.t("正在整理中，请稍后再恢复", "Organizing is in progress; try restoring again shortly"))
            return
        }
        if store.hasActiveNamesake(row) {
            app.flash(
                app.t(
                    "活跃库中已存在同名「\(row.title)」，请先重命名或清理后再恢复",
                    "An active memory named “\(row.title)” already exists. Rename or remove it first."
                )
            )
            return
        }
        do {
            try store.restoreArchived(row, app: app)
            app.flash(app.t("已恢复「\(row.title)」至活跃库", "Restored “\(row.title)” to active library"))
        } catch {
            app.flash(app.t("恢复失败，请稍后重试", "Could not restore memory"))
        }
    }
}
