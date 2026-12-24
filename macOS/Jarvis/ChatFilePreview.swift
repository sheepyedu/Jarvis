import SwiftUI
import PDFKit
import Quartz

extension TranscriptFile {
    var ext: String { (path as NSString).pathExtension.lowercased() }
    var image:Bool { ["jpeg","jpg","png","gif","webp","avif","tiff","tif","bmp","heic","heif","ico"].contains(ext) }
    var video:Bool { ["mp4","mov","m4v","webm","mpg","mpeg"].contains(ext) }
    var audio:Bool { ["m4a","mp3","aiff","wav","caf","aac","flac"].contains(ext) }
    var media:Bool { image || video || audio }
    var plain:Bool { ["txt","md","markdown","json","log","swift","csv","tsv","py","rs","js","ts","css","sh","xml","yaml","yml","sql","toml","mmd","mermaid"].contains(ext) }
    var office:Bool { ["doc","docx","ppt","pptx","xls","xlsx","rtf","pages","numbers","key","odt","ods"].contains(ext) }
    var previewable: Bool { office || media || plain || ["pdf","htm","html","svg"].contains(ext) }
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

struct ChatFilePreview: View {
    let file: TranscriptFile
    let root: URL
    let en: Bool
    var dismiss: () -> Void = {}
    @State private var markdownFolder:URL?
    @State private var officeURL:URL?
    @State private var html: String?
    @State private var document: PDFDocument?
    @State private var mediaURL: URL?
    @State private var failed = false
    var body: some View {
        VStack(spacing:10) {
            HStack {
                Label((file.path as NSString).lastPathComponent,systemImage:file.icon).lineLimit(1)
                Spacer()
                FileActions(file:file,root:root,en:en,toolbar:true)
                Button(en ? "Done" : "完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Group {
                if let officeURL { ChatOfficePreview(url:officeURL) }
                else if let mediaURL {ChatMediaPlayer(url:mediaURL,image:file.image,en:en)}
                else if let document { ChatPDF(document:document) }
                else if let html {
                    if ["mmd","mermaid"].contains(file.ext) { ChatDiagram(source:html,en:en,large:true) }
                    else if ["md","markdown"].contains(file.ext) { ScrollView {WorkReply(source:html,english:en).padding(12).environment(\.chatMediaRoot,markdownFolder ?? root).environment(\.chatProjectRoots,[root])} }
                    else if file.plain {ScrollView([.horizontal,.vertical]) { Text(verbatim:html).font(.system(.body,design:.monospaced)).textSelection(.enabled).padding(12) }}
                    else {WorkPreview(html:html)}
                }
                else if failed { ContentUnavailableView(en ? "Preview unavailable" : "无法预览此文件",systemImage:"doc.questionmark") }
                else { ProgressView() }
            }.frame(maxWidth:.infinity,maxHeight:.infinity).clipShape(.rect(cornerRadius:10))
            if html != nil && !file.plain { Text(WorkPreview.note(en)).font(.caption).foregroundStyle(.secondary) }
        }
        .padding(16).frame(minWidth:480,idealWidth:1050,maxWidth:.infinity,minHeight:360,idealHeight:780,maxHeight:.infinity)
        .task {
            guard let url = file.regular(in:root) else { failed=true;return }
            if file.office {officeURL=url}
            else if file.media {mediaURL=url}
            else if file.ext == "pdf" {
                document = PDFDocument(url:url)
                failed = document == nil
            } else if file.previewable {
                markdownFolder=url.deletingLastPathComponent()
                html = await Task.detached { try? String(contentsOf:url,encoding:.utf8) }.value
                failed = html == nil
            } else { failed=true }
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

@MainActor final class ChatPreviewWindows: NSObject, NSWindowDelegate {
    static let shared=ChatPreviewWindows()
    private var windows=[URL:NSWindow]()
    @discardableResult func show(_ file:TranscriptFile,in root:URL,en:Bool,present:Bool=true) -> NSWindow? {
        guard let url=file.resolve(in:root) else {
            guard present else{return nil}
            let panel=NSOpenPanel()
            panel.message=en ? "Select the original file to preview it. It may have moved or be outside this workspace." : "文件可能已移动或在当前工作目录之外。请选择原文件进行预览。"
            panel.canChooseDirectories=false
            panel.allowsMultipleSelection=false
            panel.begin { answer in
                guard answer == .OK,let chosen=panel.url else{return}
                let parent=chosen.deletingLastPathComponent()
                let entry=TranscriptFile(path:chosen.lastPathComponent,location:"")
                guard entry.regular(in:parent) != nil else{ NSSound.beep();return }
                self.show(entry,in:parent,en:en)
            }
            return nil
        }
        guard file.regular(in:root) != nil else {
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return nil
        }
        if let existing=windows[url] {existing.makeKeyAndOrderFront(nil);return existing}
        let screen=NSApp.keyWindow?.screen ?? NSScreen.main
        let frame=screen?.visibleFrame ?? CGRect(x:0,y:0,width:1280,height:900)
        let size=NSSize(width:min(1120,frame.width*0.86),height:min(860,frame.height*0.82))
        let window=NSWindow(contentRect:NSRect(origin:.zero,size:size),
                            styleMask:[.titled,.closable,.resizable,.miniaturizable],backing:.buffered,defer:false,screen:screen)
        window.title=url.lastPathComponent
        window.representedURL=url
        window.isReleasedWhenClosed=false
        window.delegate=self
        let host=NSHostingView(rootView:ChatFilePreview(file:file,root:root,en:en,dismiss:{[weak window] in window?.close()}))
        host.sizingOptions=[]
        window.contentView=host
        window.contentMinSize=NSSize(width:480,height:360)
        window.setContentSize(size)
        window.setFrameOrigin(NSPoint(x:frame.midX-window.frame.width/2,y:frame.midY-window.frame.height/2))
        windows[url]=window
        if present,NSApp.activationPolicy() != .prohibited {window.makeKeyAndOrderFront(nil)}
        return window
    }
    func windowWillClose(_ notification:Notification) {
        if let win=notification.object as? NSWindow,let key=win.representedURL {windows.removeValue(forKey:key)}
    }
}

struct FileActions:View {
    let file:TranscriptFile
    let root:URL
    let en:Bool
    var toolbar=false
    @State private var error=false
    var body:some View {
        ViewThatFits(in:.horizontal) {
            if toolbar {actions.labelStyle(.titleAndIcon)}
            actions.labelStyle(.iconOnly)
        }
        .font(toolbar ? .body : .callout)
        .alert(en ? "Could not access the file. Check its location and permissions." : "无法操作文件，请检查文件位置和读写权限。",isPresented:$error){}
    }
    private var actions:some View {
        HStack(spacing:10) {
            Button {save()} label: {
                Label(en ? "Save As…" : "另存为…",systemImage:"arrow.down.to.line")
            }.help(en ? "Save As…" : "另存为…")
            Button {
                guard let url=file.resolve(in:root) else{error=true;return}
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } label:{
                Label(en ? "Show in Finder":"在访达中显示",systemImage:"folder")
            }.help(en ? "Show in Finder":"在访达中显示")
        }

    }
    private func save() {
        guard let url=file.regular(in:root) else{error=true;return}
        let panel=NSSavePanel()
        panel.nameFieldStringValue=url.lastPathComponent
        panel.canCreateDirectories=true
        panel.begin { answer in
            guard answer == .OK,let destination=panel.url else{return}
            Task { @MainActor in
                do {try await Task.detached { [file,root] in try file.export(in:root,to:destination) }.value}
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
