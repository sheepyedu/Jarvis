import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Drill-down view for `总览 > 周报历史` (weekly memory digests with Markdown export).
struct MemoryWeeklyHistoryView: View {
    @EnvironmentObject private var app: JarvisStore
    @EnvironmentObject private var runtime: DreamRuntime
    @Environment(\.colorScheme) private var scheme

    let records: [MemoryRecord]
    let onBack: () -> Void

    var body: some View {
        let reports = ReportWeek.archive(home: app.home, history: runtime.history, records: records)
        return VStack(alignment: .leading, spacing: 16) {
            headerBar

            if reports.isEmpty {
                ContentUnavailableView {
                    Label(app.t("暂无周报历史", "No weekly reports yet"), systemImage: "calendar")
                } description: {
                    Text(
                        app.t(
                            "开启自动整理后，Jarvis 会在每周日 22:00 根据当周记录生成周报。",
                            "With automatic organization enabled, Jarvis generates a report from the week’s records on Sunday at 22:00."
                        )
                    )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(reports) { report in
                            weeklyCard(report)
                        }
                    }
                    .padding(.vertical, 2)
                    .padding(.horizontal, 1)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var headerBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                breadcrumb
                Spacer(minLength: 8)
                scheduleNote
            }
            VStack(alignment: .leading, spacing: 6) {
                breadcrumb
                scheduleNote
            }
        }
        .padding(.horizontal, 2)
    }

    private var breadcrumb: some View {
        HStack(spacing: 8) {
            Button(action: onBack) {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.left")
                        .font(.system(size: 12, weight: .medium))
                    Text(app.t("总览", "Overview"))
                        .font(.system(size: 13.5, weight: .medium))
                }
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Image(systemName: "chevron.right")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.tertiary)

            Text(app.t("周报历史", "Weekly Reports"))
                .font(.system(size: 18, weight: .semibold))
        }
    }

    private var scheduleNote: some View {
        Text(
            app.t(
                "每周日 22:00 自动生成",
                "Generated on Sundays at 22:00"
            )
        )
        .font(.callout)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    private func weeklyCard(_ report: ReportWeek.ArchiveEntry) -> some View {
        let digest = report.digest
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: "calendar")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text(formattedRange(digest))
                            .font(.system(size: 17, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                    }
                    Text(
                        app.t(
                            "新增 \(digest.newMemoryCount) 条记忆",
                            digest.newMemoryCount == 1
                                ? "1 new memory"
                                : "\(digest.newMemoryCount) new memories"
                        )
                    )
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(scheme == .dark ? 0.08 : 0.05), in: Capsule())
                }

                Spacer(minLength: 8)

                if let week = report.week {
                    Button(app.t("查看全文", "Read full report")) { app.showReport(week) }
                        .buttonStyle(QuietPill(compact: true))
                        .accessibilityIdentifier("memory.weeklyReport." + week.id)
                }

                Button {
                    exportMarkdown(digest)
                } label: {
                    Label(app.t("导出 Markdown", "Export Markdown"), systemImage: "arrow.down.to.line")
                        .font(.system(size: 12.5, weight: .medium))
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(
                            Color.primary.opacity(scheme == .dark ? 0.06 : 0.02),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .fixedSize()
            }

            let summaryText = String(digest.summary.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
            if !summaryText.isEmpty {
                Text(summaryText)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.primary.opacity(0.88))
                    .lineSpacing(5)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            let followUps = digest.followUps
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !followUps.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    Text(app.t("跟进事项", "Follow-ups"))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)

                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(followUps.enumerated()), id: \.offset) { _, item in
                            HStack(alignment: .top, spacing: 7) {
                                Text("·")
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundStyle(.secondary)
                                Text(item)
                                    .font(.system(size: 13.5))
                                    .foregroundStyle(.primary.opacity(0.86))
                                    .lineSpacing(3)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            scheme == .dark ? Color.white.opacity(0.045) : Color.white.opacity(0.92),
            in: shape
        )
        .overlay(shape.strokeBorder(Color.primary.opacity(scheme == .dark ? 0.10 : 0.08), lineWidth: 1))
        .shadow(color: Color.black.opacity(scheme == .dark ? 0.14 : 0.025), radius: 5, x: 0, y: 2)
    }

    private func formattedRange(_ digest: WeeklyMemoryDigest) -> String {
        let start = digest.weekStart
        let end = digest.weekEnd
        let startYear = start.prefix(4)
        let endDisplay: String
        if end.count >= 10, end.prefix(4) == startYear {
            let mmdd = end.dropFirst(5).replacingOccurrences(of: "-", with: "/")
            endDisplay = String(mmdd)
        } else {
            endDisplay = end
        }
        return app.english ? "\(start) – \(endDisplay)" : "\(start) 至 \(endDisplay)"
    }

    private func exportMarkdown(_ digest: WeeklyMemoryDigest) {
        let markdown = digest.markdown(app.english)
        let allowedChars = CharacterSet(charactersIn: "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_-")
        let sanitizedStart = String(
            digest.weekStart.unicodeScalars.map { allowedChars.contains($0) ? Character($0) : "_" }
        ).trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        let safeStem = sanitizedStart.isEmpty ? "report" : sanitizedStart

        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "weekly-memory-\(safeStem).md"
        if let mdType = UTType(filenameExtension: "md") {
            panel.allowedContentTypes = [mdType, .plainText]
        } else {
            panel.allowedContentTypes = [.plainText]
        }
        panel.title = app.t("导出 Markdown 周报", "Export Weekly Report")

        let handleResponse: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                do {
                    try markdown.write(to: url, atomically: true, encoding: .utf8)
                    app.flash(app.t("已导出 \(url.lastPathComponent)", "Exported \(url.lastPathComponent)"))
                } catch {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(markdown, forType: .string)
                    app.flash(app.t("已复制周报 Markdown 到剪贴板", "Copied weekly report Markdown to clipboard"))
                }
            }
        }

        if let keyWindow = NSApp.keyWindow {
            panel.beginSheetModal(for: keyWindow, completionHandler: handleResponse)
        } else {
            panel.begin(completionHandler: handleResponse)
        }
    }
}
