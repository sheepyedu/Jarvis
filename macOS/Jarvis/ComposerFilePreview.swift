import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Preview only the attachment the user picked. Keep the URL's literal name
/// (including spaces, # and %) and the same local-file checks as the reader.
struct ComposerFilePreview: View {
    let url: URL
    let english: Bool
    var isTemporary = false

    @Environment(\.deskDismiss) private var dismiss
    @State private var choosing = false

    var body: some View {
        let file = TranscriptFile.attachment(url)
        let root = url.deletingLastPathComponent()
        let name = isTemporary ? (english ? "Pasted image" : "粘贴的图片") : url.lastPathComponent
        if file.previewable {
            ChatFilePreview(file: file, root: root, en: english, materialName: name,
                            openWith: { choosing = true }, dismiss: { dismiss() })
                .sheetBounds(width: 820, height: 580)
                .deskSheet(isPresented: $choosing) {
                    AttachmentApplications(file: file, root: root, name: name, english: english)
                }
        } else {
            AttachmentApplications(file: file, root: root, name: name, english: english)
        }
    }
}

private struct AttachmentApplications: View {
    let file: TranscriptFile
    let root: URL
    let name: String
    let english: Bool

    @Environment(\.deskDismiss) private var dismiss
    @State private var applications: [URL] = []
    @State private var unavailable = false
    @State private var opening = false
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(english ? "Open With" : "打开方式")
                    .deskFont(.system(size: 16, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                DeskPanelClose(english ? "Close" : "关闭") { dismiss() }
            }
            HStack {
                let style = MaterialFileType(extension: file.ext).styles
                Image(deskIcon: style.icon).foregroundStyle(style.color)
                Text(verbatim: name).lineLimit(1).truncationMode(.middle)
            }
            if unavailable {
                Text(english ? "Check the file location and access permissions." : "请检查文件位置和访问权限。")
                    .foregroundStyle(.secondary)
            } else if !applications.isEmpty {
                DeskScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(applications, id: \.self) { app in
                            Button { open(using: app) } label: {
                                HStack(spacing: 9) {
                                    Image(nsImage: NSWorkspace.shared.icon(forFile: app.path))
                                        .resizable().frame(width: 24, height: 24)
                                    Text(verbatim: FileManager.default.displayName(atPath: app.path))
                                        .lineLimit(1)
                                    Spacer()
                                }
                                .padding(.horizontal, 8).frame(height: 36)
                            }
                            .buttonStyle(DeskActionStyle()).help(app.path)
                        }
                    }
                }
                .frame(height: CGFloat(min(6, applications.count)) * 36)
                .sheetInset(5)
            }
            if !unavailable {
                HStack {
                    Button(english ? "Show in Finder" : "在访达中显示", action: reveal)
                    Spacer()
                    Button(applications.isEmpty ? (english ? "Choose an app…" : "选择应用…")
                           : (english ? "Choose another app…" : "选择其他应用…"), action: choose)
                        .accessibilityIdentifier("composer.attachment.chooseApplication")
                }.deskSheetFooter(outerInset: DeskSurfaceStyle.contentInset)
            }
        }
        .padding(.horizontal, DeskSurfaceStyle.contentInset)
        .padding(.bottom, DeskSurfaceStyle.contentInset)
        .padding(.top, DeskSurfaceStyle.closeInset)
        .frame(width: 400)
        .disabled(opening)
        .task {
            guard let url = file.regular(in: root) else { unavailable = true; return }
            applications = NSWorkspace.shared.urlsForApplications(toOpen: url).filter(Self.localApp)
        }
        .deskAlert(english ? "Could not open the attachment." : "无法打开附件。", isPresented: $failed) {
            DeskAlertButton(english ? "OK" : "好", isDefault: true) {}
        }
    }

    private static func localApp(_ app: URL) -> Bool {
        guard app.isFileURL, let info = try? app.resourceValues(forKeys: [.isApplicationKey, .volumeIsLocalKey])
        else { return false }
        return info.isApplication == true && info.volumeIsLocal == true
    }

    private func reveal() {
        guard ChatPreviewWindows.shared.canPresent(), let url = file.resolve(in: root) else { failed = true; return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
        dismiss()
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.directoryURL = FileManager.default.urls(for: .applicationDirectory, in: .localDomainMask).first
        panel.allowedContentTypes = [.applicationBundle]
        panel.message = english ? "Choose an app to open \(name)." : "选择用于打开「\(name)」的应用。"
        ChatPreviewWindows.shared.choose(panel) { app in open(using: app) }
    }

    private func open(using app: URL) {
        guard !opening, ChatPreviewWindows.shared.canPresent(), Self.localApp(app),
              let url = file.regular(in: root) else { failed = true; return }
        opening = true
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init()) { _, error in
            Task { @MainActor in
                opening = false
                if error != nil { failed = true } else { dismiss() }
            }
        }
    }
}
