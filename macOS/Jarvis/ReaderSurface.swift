import AppKit
import SwiftUI
import WebKit

struct ReaderSettings: Equatable, Sendable {
    var en: Bool
    var dark: Bool
    var points: Int
    var family: String
    var root: URL?
    var projects: [URL]
}

struct ReaderPage: Equatable, Sendable {
    var session: String
    var settings: ReaderSettings
    var rows: [ReaderRow]
    var offset: Int
    var highlight: String
    var jump: UUID?
    var fraction: CGFloat
    var bottom: Int
    var quotePreview = false
}

/// Swift serializes only changed messages. Each coordinator has a single
/// background parser and one pending snapshot, even at high token rates.
private actor ReaderParser {
    private var stream = StreamingMarkdown()
    private var turn: String?
    private let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        return formatter
    }()

    func changes(_ page: ReaderPage, from previous: ReaderPage?) -> [String: String] {
        let options = page.settings
        var changed = [String: String]()
        var old = [String: ReaderRow]()
        if let previous, page.session == previous.session, page.quotePreview == previous.quotePreview,
           options.en == previous.settings.en,
           options.root == previous.settings.root, options.projects == previous.settings.projects {
            for row in previous.rows { old[row.turn] = row }
        } else {
            turn = nil
            stream = StreamingMarkdown()
        }
        for row in page.rows {
            if Task.isCancelled { break }
            guard old[row.turn] != row else { continue }
            if page.quotePreview {
                changed[row.turn] = ReaderHTML.quotedMarkdown(row.text, en: options.en)
                continue
            }
            if row.live && !row.user && turn != row.turn {
                turn = row.turn
                stream = StreamingMarkdown()
            }
            let prior = old[row.turn]
            let incremental = row.live && !row.user && prior?.live == true && prior?.waiting == false &&
                !stream.authored.isEmpty && stream.authored == prior?.text
            changed[row.turn] = row.html(en: options.en, root: options.root, projects: options.projects,
                                         parser: &stream, clock: clock, incremental: incremental)
        }
        if turn != nil && !page.rows.contains(where: { $0.live }) {
            turn = nil
            stream = StreamingMarkdown()
        }
        return changed
    }
}

struct ReaderEvent {
    let action: String
    let id: String
    let value: String
    var language = ""
}

struct ReaderSurface: NSViewRepresentable {
    let page: ReaderPage
    let active: Bool
    let receive: (ReaderEvent) -> Void

    final class View: WKWebView {
        // Do not expose open/download/navigation actions to generated content.
        override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
            super.willOpenMenu(menu, with: event)
            let allowed = ["copy:", "selectAll:", "lookUpInDictionary:"]
            for item in menu.items where !allowed.contains(item.action.map(NSStringFromSelector) ?? "") {
                menu.removeItem(item)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> View {
        let config = WorkPreview.Guard.configuration()
        let coordinator = context.coordinator
        let controller = config.userContentController
        controller.add(coordinator, contentWorld: .defaultClient, name: "reader")
        if let url = Bundle.main.url(forResource: "katex.min", withExtension: "js", subdirectory: "Math"),
           let source = try? String(contentsOf: url, encoding: .utf8) {
            controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentEnd,
                                                  forMainFrameOnly: true, in: .defaultClient))
        }
        controller.addUserScript(WKUserScript(source: ReaderDocument.script, injectionTime: .atDocumentEnd,
                                              forMainFrameOnly: true, in: .defaultClient))
        let view = View(frame: .zero, configuration: config)
        view.setValue(false, forKey: "drawsBackground")
        view.allowsBackForwardNavigationGestures = false
        view.allowsMagnification = false
        view.navigationDelegate = coordinator
        view.identifier = .init("chat.reader")
        coordinator.view = view
        coordinator.load()
        return view
    }

    func updateNSView(_ view: View, context: Context) {
        let coordinator = context.coordinator
        coordinator.receive = receive
        coordinator.active = active
        if !active, let first = view.window?.firstResponder as? NSView,
           first === view || first.isDescendant(of: view) {
            view.window?.makeFirstResponder(nil)
        }
        coordinator.offer(page)
    }

    static func dismantleNSView(_ view: View, coordinator: Coordinator) {
        coordinator.stop()
        view.navigationDelegate = nil
        view.configuration.userContentController.removeScriptMessageHandler(forName: "reader", contentWorld: .defaultClient)
        view.stopLoading()
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        weak var view: View?
        var receive: ((ReaderEvent) -> Void)?
        var active = true
        private let parser = ReaderParser()
        private var requested: ReaderPage?
        private var rendered: ReaderPage?
        private var ready = false
        private var opening = false
        private var failures = 0
        private var job: Task<Void, Never>?
        private var parsing = false
        private var lastEdge: String?
        private var thumbnails = [UUID: Task<Void, Never>]()

        func load() {
            ready = false
            opening = true
            rendered = nil
            view?.loadHTMLString(ReaderDocument.html, baseURL: nil)
        }

        func stop() {
            job?.cancel()
            job = nil
            cancelThumbnails()
            receive = nil
            requested = nil
            rendered = nil
            view = nil
        }

        private func cancelThumbnails() {
            for job in thumbnails.values { job.cancel() }
            thumbnails.removeAll()
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let allow = opening && action.targetFrame?.isMainFrame == true &&
                action.navigationType == .other && action.request.url?.absoluteString == "about:blank"
            if allow { opening = false }
            decisionHandler(allow ? .allow : .cancel)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            ready = true
            drain()
        }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { recover() }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { recover() }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { recover() }

        private func recover() {
            job?.cancel()
            job = nil
            parsing = false
            cancelThumbnails()
            ready = false
            failures += 1
            if failures <= 1 { load() }
            else { receive?(.init(action: "failed", id: "", value: "")) }
        }

        func offer(_ page: ReaderPage) {
            if requested?.session != page.session {
                // A discarded parse has not touched the DOM. Once a patch is
                // in flight, finish it before diffing against the next page.
                if parsing {
                    job?.cancel()
                    job = nil
                    parsing = false
                }
                cancelThumbnails()
                view?.alphaValue = 0
            }
            guard requested != page else { return }
            requested = page
            drain()
        }

        private func drain() {
            guard ready, job == nil, requested != nil else { return }
            job = Task { [weak self] in
                guard let self, !Task.isCancelled else { return }
                while let page = requested, page != rendered, !Task.isCancelled {
                    let old = rendered
                    parsing = true
                    let changes = await parser.changes(page, from: old)
                    guard !Task.isCancelled, let view else { return }
                    parsing = false
                    guard requested?.session == page.session else { continue }
                    let settings = page.settings
                    let order: [[Any]] = page.rows.map { [$0.turn, $0.id, $0.user] }
                    let payload: [String: Any] = [
                        "session":page.session, "en":settings.en, "dark":settings.dark, "points":settings.points,
                        "family":settings.family, "order":order, "html":changes, "offset":page.offset,
                        "prepend":page.offset < (old?.offset ?? 0), "styleChanged":old?.settings != settings,
                        "highlight":page.highlight, "jump":page.jump?.uuidString ?? "", "y":Double(page.fraction),
                        "bottom":old?.session == page.session && old?.bottom != page.bottom,
                        "quotePreview":page.quotePreview
                    ]
                    let success = await withCheckedContinuation { continuation in
                        view.callAsyncJavaScript("return globalThis.transcript.apply(payload)",
                            arguments: ["payload":payload], in: nil, in: .defaultClient) { result in
                            continuation.resume(returning: (try? result.get() as? Bool) == true)
                        }
                    }
                    guard !Task.isCancelled else { return }
                    guard success else { recover(); return }
                    rendered = page
                    revealIfCurrent()
                }
                job = nil
                // A → B → A can finish without any DOM patch at all.
                revealIfCurrent()
            }
        }

        private func revealIfCurrent() {
            guard let rendered, requested?.session == rendered.session, let view, view.alphaValue == 0 else { return }
            view.alphaValue = 1
            receive?(.init(action:"ready",id:"",value:rendered.session))
            if let lastEdge { receive?(.init(action:"edge",id:"",value:lastEdge)) }
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.webView === view, message.frameInfo.isMainFrame,
                  let data = message.body as? [String: String], let session = data["session"],
                  let page = requested, session == page.session, let action = data["action"],
                  let id = data["id"], let value = data["value"] else { return }
            if action == "edge" { lastEdge = value }
            if action == "thumbnail" {
                guard let row = page.rows.first(where: { $0.id == id }), let root = page.settings.root else { return }
                let projects = row.full ? page.settings.projects : []
                if let path = row.activity?.steps.first(where: { $0.id == value })?.generatedImage,
                   let (file, folder) = GeneratedImageRow.reference(path, root: root, projects: projects) {
                    thumbnail(file, in: folder, session: session, turn: row.turn, key: value)
                } else if let file = TranscriptFile.parse(value), file.image || file.video {
                    thumbnail(file, in: file.base(root, projects: projects), session: session, turn: row.turn, key: value)
                }
            } else if active || action == "edge" || action == "earlier" {
                receive?(.init(action: action, id: id, value: value, language: data["language"] ?? ""))
            }
        }

        private func thumbnail(_ file: TranscriptFile, in base: URL, session: String, turn: String, key: String) {
            let token = UUID()
            thumbnails[token] = Task { [weak self] in
                defer { self?.thumbnails[token] = nil }
                let image = await ThumbnailJobs.shared.load(file, in: base)
                guard !Task.isCancelled else { return }
                let data = await Task.detached(priority: .utility) {
                    guard let image, let jpeg = NSBitmapImageRep(cgImage: image)
                        .representation(using: .jpeg, properties: [.compressionFactor: 0.88]) else { return "" }
                    return "data:image/jpeg;base64," + jpeg.base64EncodedString()
                }.value
                guard !Task.isCancelled, self?.requested?.session == session else { return }
                self?.view?.callAsyncJavaScript("globalThis.transcript.thumbnail(turn,key,data)", arguments: [
                    "turn":turn, "key":key, "data":data
                ], in:nil, in:.defaultClient) { _ in }
            }
        }
    }
}
