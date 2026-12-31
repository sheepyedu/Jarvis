import SwiftUI
import PDFKit
import Quartz
import QuartzCore

extension TranscriptFile {
    var ext: String { (path as NSString).pathExtension.lowercased() }
    static let imageExtensions: Set<String> = ["jpeg","jpg","png","gif","webp","avif","tiff","tif","bmp","heic","heif","ico"]
    var image: Bool { Self.imageExtensions.contains(ext) }
    static let videoExtensions: Set<String> = ["mp4","mov","m4v","webm","mpg","mpeg"]
    var video: Bool { Self.videoExtensions.contains(ext) }
    static let audioExtensions: Set<String> = ["m4a","mp3","aiff","wav","caf","aac","flac"]
    var audio: Bool { Self.audioExtensions.contains(ext) }
    var media:Bool { image || video || audio }
    static let plainExtensions: Set<String> = ["txt","eml","md","markdown","json","jsonl","log","swift","csv","tsv","py","rs","js","ts","css","sh","xml","yaml","yml","sql","toml","mmd","mermaid"]
    var plain: Bool { Self.plainExtensions.contains(ext) }
    static let officeExtensions: Set<String> = ["doc","docx","ppt","pptx","xls","xlsx","rtf","pages","numbers","key","odt","ods"]
    var office: Bool { Self.officeExtensions.contains(ext) }
    static let previewExtensions = imageExtensions.union(videoExtensions).union(audioExtensions)
        .union(plainExtensions).union(officeExtensions).union(["pdf","htm","html","svg"])
    var previewable: Bool { Self.previewExtensions.contains(ext) }
    var icon: String { image ? "photo" : video ? "film" : audio ? "waveform" : plain ? "doc.text" : ext == "pdf" ? "doc.richtext" : office ? "doc.text" : previewable ? "globe" : "doc" }
    func regular(in root:URL) -> URL? {
        guard let file = resolve(in:root), (try? file.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile) == true else { return nil }
        return file
    }
    func export(in root:URL, to destination:URL) throws {
        guard let source = regular(in:root), destination.isFileURL else { throw CocoaError(.fileReadNoPermission) }
        if destination.resolvingSymlinksInPath().standardizedFileURL == source.standardizedFileURL { return }
        let fm = FileManager.default
        let staging = try fm.url(for:.itemReplacementDirectory,in:.userDomainMask,appropriateFor:destination,create:true)
        defer { try? fm.removeItem(at:staging) }
        let copy = staging.appendingPathComponent(source.lastPathComponent)
        try fm.copyItem(at:source,to:copy)
        guard (try fm.attributesOfItem(atPath:copy.path)[.type] as? FileAttributeType) == .typeRegular,
              regular(in:root) == source else { throw CocoaError(.fileReadNoPermission) }
        if fm.fileExists(atPath:destination.path) {
            guard (try fm.attributesOfItem(atPath:destination.path)[.type] as? FileAttributeType) == .typeRegular else {
                throw CocoaError(.fileWriteNoPermission)
            }
            _ = try fm.replaceItemAt(destination,withItemAt:copy)
        } else { try fm.moveItem(at:copy,to:destination) }
    }
}

/// Both transcript renderers pass a message and slot, never a path supplied by
/// the reader. Only the desktop entry holds the original file's bookmark.
struct SentAttachmentPreview: Identifiable {
    let id: URL
    let file: TranscriptFile

    @MainActor init?(_ entry: Entry, at index: Int, app: JarvisStore) {
        guard entry.user, let attachment = entry.attachment(at: index), let url = attachment.url else {
            app.flash(app.t("找不到此附件的原件，请重新添加附件。", "Original unavailable. Please attach the file again."), kind: .warning)
            return nil
        }
        let reference = TranscriptFile(path: attachment.name, location: "", attachment: attachment)
        guard reference.previewable else {
            app.flash(app.t("暂不支持预览此格式。", "This file format cannot be previewed."), kind: .warning)
            return nil
        }
        guard let original = reference.regular(in: url.deletingLastPathComponent()),
              FileManager.default.isReadableFile(atPath: original.path) else {
            app.flash(app.t("无法读取附件，请检查文件位置和读取权限。", "Check the file location and read permissions."), kind: .warning)
            return nil
        }
        id = original
        file = reference
    }
}

extension View {
    func sentAttachmentPreview(_ selection: Binding<SentAttachmentPreview?>, english: Bool) -> some View {
        deskSheet(item: selection) { original in
            ChatFilePreview(file: original.file, root: original.id.deletingLastPathComponent(), en: english,
                            materialName: original.file.path, dismiss: { selection.wrappedValue = nil })
                .id(original.id).sheetBounds(width: 980, height: 720)
        }
    }
}

struct ChatFilePreview: View {
    let file: TranscriptFile
    let root: URL
    let en: Bool
    var remote: ChatRemoteContext? = nil
    var materialName: String?
    var openWith: (() -> Void)?
    var dismiss: () -> Void = {}
    @State private var remoteImage:Data?
    @State private var remoteMarkdown:ChatRemoteContext?
    @State private var temporaryFolder:URL?
    @State private var markdownFolder:URL?
    @State private var officeURL:URL?
    @State private var html: String?
    @State private var document: PDFDocument?
    @State private var mediaURL: URL?
    @State private var failed = false
    @State private var documentPage: Int64 = 0
    @State private var slice: DocumentWindow?
    private var usesText: Bool { file.previewable && !file.office && !file.media && file.ext != "pdf" }
    var body: some View {
        VStack(spacing:10) {
            HStack {
                Label {
                    Text(verbatim: materialName ?? (file.path as NSString).lastPathComponent)
                        .lineLimit(1).truncationMode(.middle)
                } icon: {
                    if openWith != nil {
                        let style = MaterialFileType(extension: file.ext).styles
                        Image(deskIcon: style.icon).foregroundStyle(style.color)
                    } else {
                        Image(deskIcon: file.icon)
                    }
                }
                Spacer()
                if let openWith {
                    Button(en ? "Open With…" : "打开方式…", action: openWith)
                        .fixedSize().accessibilityIdentifier("composer.attachment.openWith")
                }
                if materialName == nil { FileActions(file:file,root:root,en:en,toolbar:true,remote:remote) }
                DeskPanelClose(en ? "Close" : "关闭") { dismiss() }
            }
            Group {
                if let officeURL { ChatOfficePreview(url:officeURL) }
                else if let mediaURL {ChatMediaPlayer(url:mediaURL,image:file.image,en:en,remote:remote,remoteImageData:remoteImage,
                    localSource:{file.regular(in:root)})}
                else if let document { ChatPDF(document:document) }
                else if let slice, slice.count > 1 {
                    VStack(spacing: 10) {
                        DeskScrollView([.horizontal,.vertical]) {
                            Text(verbatim:slice.text).font(.system(.body,design:.monospaced)).textSelection(.enabled).padding(12)
                        }.id(slice.index)
                        HStack {
                            Text(en ? "Large file · Plain text" : "大文件 · 原文预览").foregroundStyle(.secondary)
                            Spacer()
                            Button(en ? "Previous" : "上一页") { documentPage -= 1 }.disabled(documentPage == 0)
                            Text("\(slice.index + 1) / \(slice.count)").monospacedDigit()
                            Button(en ? "Next" : "下一页") { documentPage += 1 }.disabled(documentPage + 1 >= slice.count)
                        }.deskActionGroup().disabled(documentPage != slice.index)
                    }
                }
                else if let html {
                    if ["mmd","mermaid"].contains(file.ext) { ChatDiagram(source:html,en:en,large:true) }
                    else if ["md","markdown"].contains(file.ext) { DeskScrollView {WorkReply(source:html,english:en).padding(12).environment(\.chatMediaRoot,materialName == nil ? (markdownFolder ?? root) : nil).environment(\.chatProjectRoots,remote == nil && materialName == nil ? [root] : []).environment(\.chatRemoteContext,remoteMarkdown)} }
                    else if file.plain {
                        DeskScrollView([.horizontal,.vertical]) {
                            Text(verbatim:html).font(.system(.body,design:.monospaced)).textSelection(.enabled).padding(12)
                                #if JARVIS_TODO_WINDOW_TEST
                                .windowTarget("preview-content-" + html)
                                #endif
                        }
                    }
                    else {WorkPreview(html:html)}
                }
                else if failed {
                    ContentUnavailableView(en ? "Preview unavailable" : "无法预览此文件",deskIcon:"doc.questionmark")
                        #if JARVIS_TODO_WINDOW_TEST
                        .windowTarget("preview-failed")
                        #endif
                }
                else { ProgressView() }
            }.frame(maxWidth:.infinity,maxHeight:.infinity).clipShape(.rect(cornerRadius:10))
            if html != nil && !file.plain { Text(WorkPreview.note(en)).deskFont(.caption).foregroundStyle(.secondary) }
        }
        .padding(DeskSurfaceStyle.titledInsets(content: materialName == nil ? 16 : DeskSurfaceStyle.contentInset))
        .frame(minWidth:480,idealWidth:1050,maxWidth:.infinity,minHeight:360,idealHeight:780,maxHeight:.infinity)
        .task(id: documentPage) {
            if usesText {
                let index = documentPage
                failed = false
                let old = slice?.version
                do {
                    let page = try await DocumentWindow.load(file:file,root:root,remote:remote,page:index,previous:old)
                    try Task.checkCancellation()
                    guard documentPage == index else { return }
                    if let remote {
                        let path = try RemoteFilePreviewReader.resolve(context:remote,path:file.path)
                        remoteMarkdown=ChatRemoteContext(serverID:remote.serverID,serverInstanceID:remote.serverInstanceID,
                            workspacePath:(path as NSString).deletingLastPathComponent)
                    } else { markdownFolder = file.regular(in:root)?.deletingLastPathComponent() }
                    slice = page
                    html = page.count == 1 ? page.text : nil
                } catch {
                    guard !Task.isCancelled else {return}
                    html = nil; slice = nil; failed = true
                }
                return
            }
            if let remote {
                do { try await loadRemote(remote) }
                catch { if !Task.isCancelled { failed=true } }
                return
            }
            guard let url = file.regular(in:root) else { failed=true;return }
            if file.office {officeURL=url}
            else if file.media {mediaURL=url}
            else if file.ext == "pdf" {
                document = PDFDocument(url:url)
                failed = document == nil
            } else { failed=true }
        }
        .onDisappear {
            if remote != nil, let url=mediaURL, file.video || file.audio {
                Task { await RemoteMediaRangeProxy.shared.unregister(token:url.deletingLastPathComponent().lastPathComponent) }
            }
            if let temporaryFolder { try? FileManager.default.removeItem(at:temporaryFolder) }
            temporaryFolder=nil
            officeURL=nil
            mediaURL=nil
            remoteImage=nil
        }
    }

    private func loadRemote(_ context:ChatRemoteContext) async throws {
        guard file.previewable else {throw RemoteMediaError.invalidPath}
        let path=try RemoteFilePreviewReader.resolve(context:context,path:file.path)
        if file.video || file.audio {
            let proxy=RemoteMediaRangeProxy.shared
            let url=try await proxy.register(context:context,remotePath:file.path,filename:(path as NSString).lastPathComponent)
            if Task.isCancelled {
                await proxy.unregister(token:url.deletingLastPathComponent().lastPathComponent)
            } else {mediaURL=url}
            return
        }
        let cap = file.image ? Int64(RemoteMediaLimits.maxImageBytes) : RemoteMediaLimits.maxFullReadBytes
        let data=try await RemoteFilePreviewReader().readAll(context:context,path:file.path,maxBytes:cap)
        try Task.checkCancellation()
        if file.image {
            remoteImage=data
            mediaURL=root // A stable view identity only. The player decodes the verified bytes.
        } else if file.office {
            let url=try await Self.privateCopy(data,ext:file.ext)
            if Task.isCancelled {
                try? FileManager.default.removeItem(at:url.deletingLastPathComponent())
                return
            }
            temporaryFolder=url.deletingLastPathComponent()
            officeURL=url
        } else if file.ext == "pdf" {
            document=PDFDocument(data:data)
            failed=document == nil
        } else { throw RemoteMediaError.invalidPath }
    }

    // Quick Look needs a URL. PDFKit and the text/image viewers can consume memory directly.
    nonisolated private static func privateCopy(_ data:Data,ext:String) async throws -> URL {
        let fm=FileManager.default
        #if JARVIS_SANDBOX
        let folder=SandboxRuntime.scratchDirectory.appendingPathComponent("JarvisPreview-"+UUID().uuidString,isDirectory:true)
        #else
        let folder=fm.temporaryDirectory.appendingPathComponent("JarvisPreview-"+UUID().uuidString,isDirectory:true)
        #endif
        try fm.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        do {
            let url=folder.appendingPathComponent("Preview."+ext)
            guard fm.createFile(atPath:url.path,contents:data,attributes:[.posixPermissions:0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            try Task.checkCancellation()
            return url
        } catch {
            try? fm.removeItem(at:folder)
            throw error
        }
    }
}

private struct ChatOfficePreview: NSViewRepresentable {
    let url: URL
    func makeNSView(context:Context) -> QLPreviewView {
        let view=QLPreviewView(frame:.zero,style:.normal)!
        view.shouldCloseWithWindow=false
        return view
    }
    func updateNSView(_ view:QLPreviewView,context:Context) {
        if view.previewItem?.previewItemURL != url {view.previewItem=url as NSURL}
    }
    static func dismantleNSView(_ view:QLPreviewView,coordinator:()) {view.close()}
}

/// An independent document preview can take keyboard focus without becoming
/// the main Jarvis window used for navigation and notifications.
@MainActor private final class ChatPreviewPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func reveal() {
        guard NSApp.activationPolicy() != .prohibited else { return }
        if isMiniaturized {
            deminiaturize(nil)
            makeKeyAndOrderFront(nil)
            return
        }
        guard !isVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            makeKeyAndOrderFront(nil)
            return
        }

        // Animate the title bar and the document together. The final frame is
        // already known, so SwiftUI never needs to negotiate the window size.
        let target = frame
        let minimum = frameRect(forContentRect: NSRect(origin: .zero, size: contentMinSize)).size
        let scale = min(1, max(0.94, minimum.width / target.width, minimum.height / target.height))
        let start = target.insetBy(
            dx: floor(target.width * (1 - scale) / 2),
            dy: floor(target.height * (1 - scale) / 2))
        setFrame(start, display: false)
        alphaValue = 0.16
        makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.22
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().setFrame(target, display: true)
            animator().alphaValue = 1
        }
    }
}

@MainActor final class ChatPreviewWindows: NSObject, NSWindowDelegate {
    static let shared=ChatPreviewWindows()
    private struct Key:Hashable {
        let address:String
        let instance:String?
    }
    private var windows = [Key: ChatPreviewPanel]()
    var canPresent: () -> Bool = { true }
    private var panels = [ObjectIdentifier: NSSavePanel]()

    func choose(_ panel: NSSavePanel, completion: @escaping (URL) -> Void) {
        present(panel) {
            if let url = panel.url { completion(url) }
        }
    }

    func chooseFiles(_ panel: NSOpenPanel, completion: @escaping ([URL]) -> Void) {
        present(panel) { completion(panel.urls) }
    }

    private func present(_ panel: NSSavePanel, completion: @escaping () -> Void) {
        guard canPresent() else { return }
        let id = ObjectIdentifier(panel)
        panels[id] = panel
        panel.begin { [weak self] answer in
            guard let self, self.panels.removeValue(forKey: id) != nil,
                  answer == .OK, self.canPresent() else { return }
            completion()
        }
    }

    func closeAll() {
        // Invalidate callbacks first. A delayed completion must not reopen a file
        // even if the user has already signed into a new session.
        let pending = panels.values
        panels.removeAll()
        for panel in pending { panel.cancel(nil) }
        for window in Array(windows.values) {
            window.orderOut(nil)
            window.close()
            window.contentView = nil
        }
        windows.removeAll()
    }

    @discardableResult func show(_ file:TranscriptFile,in root:URL,en:Bool,present:Bool=true,remote:ChatRemoteContext?=nil) -> NSWindow? {
        guard canPresent() else { return nil }
        let url:URL?
        let key:Key
        if let remote {
            guard let path=try? RemoteFilePreviewReader.resolve(context:remote,path:file.path) else {return nil}
            key=Key(address:"remote://\(remote.serverID)/\(path)",instance:remote.serverInstanceID)
            url=nil
        } else if let local=file.resolve(in:root) {
            guard file.regular(in:root) != nil else {
                NSWorkspace.shared.activateFileViewerSelecting([local])
                return nil
            }
            key=Key(address:local.absoluteString,instance:nil)
            url=local
        } else {
            guard present else{return nil}
            let panel=NSOpenPanel()
            panel.message=en ? "Select the original file to preview it. It may have moved or be outside this workspace." : "文件可能已移动或在当前工作目录之外。请选择原文件进行预览。"
            panel.canChooseDirectories=false
            panel.allowsMultipleSelection=false
            choose(panel) { chosen in
                let parent=chosen.deletingLastPathComponent()
                let entry=TranscriptFile(path:chosen.lastPathComponent,location:"")
                guard entry.regular(in:parent) != nil else{ NSSound.beep();return }
                self.show(entry,in:parent,en:en)
            }
            return nil
        }
        if let existing = windows[key] {
            if present { existing.reveal() }
            return existing
        }
        let screen=NSApp.keyWindow?.screen ?? NSScreen.main
        let frame=screen?.visibleFrame ?? CGRect(x:0,y:0,width:1280,height:900)
        let size=NSSize(width:min(1120,frame.width*0.86),height:min(860,frame.height*0.82))
        let window = ChatPreviewPanel(contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false, screen: screen)
        window.animationBehavior = .none
        window.hidesOnDeactivate = false
        window.isFloatingPanel = false
        window.title=url?.lastPathComponent ?? (file.path as NSString).lastPathComponent
        window.representedURL=url
        window.isReleasedWhenClosed=false
        window.delegate=self
        let preview = ChatFilePreview(file: file, root: root, en: en, remote: remote,
                                      dismiss: { [weak window] in window?.close() })
            .deskPanelCloseLayer()
            .deskPanelHost()
            .deskTypography()
        let host = NSHostingView(rootView: preview)
        host.sizingOptions=[]
        window.contentView=host
        window.contentMinSize=NSSize(width:480,height:360)
        window.setContentSize(size)
        window.setFrameOrigin(NSPoint(x:frame.midX-window.frame.width/2,y:frame.midY-window.frame.height/2))
        windows[key]=window
        if present { window.reveal() }
        return window
    }
    func windowWillClose(_ notification:Notification) {
        if let win=notification.object as? NSWindow,let key=windows.first(where:{$0.value === win})?.key {
            windows.removeValue(forKey:key)
            if key.instance != nil {win.contentView=nil}
        }
    }
}

struct FileActions:View {
    let file:TranscriptFile
    let root:URL
    let en:Bool
    var toolbar=false
    var remote:ChatRemoteContext? = nil
    private var saveTitle:String { remote == nil ? (en ? "Save As…" : "另存为…") : (en ? "Download & Save As…" : "下载并另存为…") }
    @State private var error=false
    var body:some View {
        ViewThatFits(in:.horizontal) {
            if toolbar {actions.labelStyle(.titleAndIcon)}
            actions.labelStyle(.iconOnly).deskBarControl()
        }
        .deskFont(toolbar ? .body : .callout)
        .deskAlert(en ? "Could not access the file. Check its location and permissions." : "无法操作文件，请检查文件位置和读写权限。",isPresented:$error) {
            DeskAlertButton(en ? "OK" : "好", isDefault: true) {}
        }
    }
    private var actions:some View {
        HStack(spacing:10) {
            Button {save()} label: {
                Label(saveTitle,deskIcon:"arrow.down.to.line")
            }.help(saveTitle)
            if let remote {
                Button {
                    guard let path=try? RemoteFilePreviewReader.resolve(context:remote,path:file.path) else {error=true;return}
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(path,forType:.string)
                } label:{
                    Label(en ? "Copy remote path":"复制远端路径",deskIcon:"doc.on.doc")
                }.help(en ? "Copy remote path":"复制远端路径")
            } else {
                Button {
                    guard let url=file.resolve(in:root) else{error=true;return}
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } label:{
                    Label(en ? "Show in Finder":"在访达中显示",deskIcon:"folder")
                }.help(en ? "Show in Finder":"在访达中显示")
            }
        }

    }
    private func save() {
        let panel=NSSavePanel()
        if let remote {
            guard let path=try? RemoteFilePreviewReader.resolve(context:remote,path:file.path) else {error=true;return}
            panel.nameFieldStringValue=(path as NSString).lastPathComponent
        } else {
            guard let url=file.regular(in:root) else{error=true;return}
            panel.nameFieldStringValue=url.lastPathComponent
        }
        panel.canCreateDirectories=true
        ChatPreviewWindows.shared.choose(panel) { destination in
            Task { @MainActor in
                do {
                    if let remote {
                        try await RemoteFilePreviewReader().download(context:remote,path:file.path,to:destination)
                    } else {
                        try await Task.detached { [file,root] in try file.export(in:root,to:destination) }.value
                    }
                }
                catch {self.error=true}
            }
        }
    }
}

private struct ChatPDF: NSViewRepresentable {
    let document: PDFDocument
    func makeNSView(context:Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePageContinuous
        view.document = document
        view.autoScales = true
        return view
    }
    func updateNSView(_ view:PDFView,context:Context) {
        if view.document !== document { view.document=document }
    }
}
