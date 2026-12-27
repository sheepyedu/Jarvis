import SwiftUI
import WebKit

/// A static document stays isolated from the native transcript. It has no bridge to
/// Jarvis, its filesystem tools or the authenticated agents.
struct WorkPreview: NSViewRepresentable {
    let html: String
    var diagram: String? = nil
    var measured: ((CGFloat) -> Void)? = nil
    var open: ((URL) -> Void)? = nil
    var inlineFiles=0
    static func note(_ en: Bool) -> String {
        en
            ? "Local preview · Scripts, external resources and navigation are off."
            : "本地预览 · 已禁用脚本、外部资源和页面跳转"
    }

    final class Surface: WKWebView {
        // A fitted formula has no vertical document to scroll. Keep horizontal
        // pans and clicks in WebKit, leave vertical gestures to the transcript.
        var embedded=false
        override func hitTest(_ point:NSPoint)->NSView? {
            if embedded,let event=NSApp.currentEvent,event.type == .scrollWheel,
               abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) {return nil}
            return super.hitTest(point)
        }
        override func scrollWheel(with event:NSEvent) {
            if embedded,abs(event.scrollingDeltaY)>abs(event.scrollingDeltaX),let parent=enclosingScrollView {
                parent.scrollWheel(with:event)
            } else {super.scrollWheel(with:event)}
        }
        // Disable browser actions such as opening a link in another app or saving a resource.
        override func menu(for event: NSEvent) -> NSMenu? { nil }
    }
    @MainActor final class Guard: NSObject, WKNavigationDelegate, WKUIDelegate {
        var diagram:String?
        var inlineFiles=0
        var measured: ((CGFloat) -> Void)?
        private static let diagramJS:String? = {
            let scripts=["katex.min","diagram"].compactMap { file -> String? in
                guard let url=Bundle.main.url(forResource:file,withExtension:"js",subdirectory:"Math") else{return nil}
                return try? String(contentsOf:url,encoding:.utf8)
            }
            return scripts.count==2 ? scripts.joined(separator:";\n") : nil
        }()
        var open: ((URL) -> Void)?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard !paused else {return}
            if let diagram {
                guard let script=Self.diagramJS else{return}
                webView.callAsyncJavaScript(script+"\nreturn await JarvisDiagram.draw(source)",
                    arguments:["source":diagram],in:nil,in:.defaultClient) { _ in }
                return
            }
            guard let measured else { return }
            let key = generation
            webView.evaluateJavaScript("document.body.getBoundingClientRect().height") { [weak self] value, _ in
                guard key == self?.generation, let h = value as? Double, h.isFinite else {return}
                measured(ceil(h)+2)
            }
        }
        var generation = UUID()
        var previous: String?
        private var opening = false
        private static let rules = """
            [
                {"trigger":{"url-filter":".*"},"action":{"type":"block"}},
                {"trigger":{"url-filter":"^about:blank$"},"action":{"type":"ignore-previous-rules"}},
                {"trigger":{"url-filter":"^data:image/","resource-type":["image"]},"action":{"type":"ignore-previous-rules"}}
            ]
            """
        static func configuration() -> WKWebViewConfiguration {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            config.defaultWebpagePreferences.allowsContentJavaScript = false
            config.preferences.javaScriptCanOpenWindowsAutomatically = false
            config.allowsAirPlayForMediaPlayback = false
            config.mediaTypesRequiringUserActionForPlayback = .all
            return config
        }
        private var reloads=[Date]()
        private var paused=false
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            guard !paused, let source=previous, webView.navigationDelegate === self else { return }
            generation=UUID()
            let now=Date()
            reloads.removeAll { now.timeIntervalSince($0)>60 }
            guard reloads.count < 2 else {
                paused=true
                opening = true
                webView.loadHTMLString(JarvisLanguage.text("<p>预览已暂停，请查看源文或重新打开。</p>", "<p>Preview paused. View the source or reopen this preview.</p>"), baseURL:nil)
                return
            }
            reloads.append(now)
            previous=nil
            render(source, in:webView)
        }
        func render(_ source: String, in view: WKWebView) {
            guard previous != source else { return }
            paused=false
            previous = source
            let next = UUID()
            generation = next
            view.navigationDelegate = self
            view.uiDelegate = self
            view.allowsLinkPreview = false
            view.allowsBackForwardNavigationGestures = false
            view.stopLoading()
            opening = false
            // Only static rules, never message text, enter the platform rule cache.
            WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: "jarvis-work-local-html-v1", encodedContentRuleList: Self.rules
            ) { [weak self, weak view] rule, _ in
                guard let self, let view, self.generation == next else { return }
                self.opening = true
                guard let rule else {
                    view.loadHTMLString(JarvisLanguage.text("<p>无法启用安全预览</p>", "<p>Local preview unavailable.</p>"), baseURL: nil)
                    return
                }
                let control = view.configuration.userContentController
                control.removeAllContentRuleLists()
                control.add(rule)
                let policy = """
                    <!doctype html><meta charset="utf-8">
                    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'none'; style-src 'unsafe-inline'; img-src data:; form-action 'none'; base-uri 'none'; frame-src 'none'; object-src 'none'; connect-src 'none'">
                    <meta name="referrer" content="no-referrer">
                    <meta http-equiv="x-dns-prefetch-control" content="off">
                    <style>
                    :where(body){overflow-wrap:anywhere;font:15px/1.55 system-ui;margin:16px}
                    :where(img,video,svg){max-width:100%}
                    :where(pre){white-space:pre-wrap}
                    :where(table){width:100%;border-collapse:collapse;font-size:14px}
                    :where(th,td){padding:8px 10px;text-align:start;vertical-align:top;border:1px solid #C4CEC5}
                    :where(th){background:#E8EDE5;color:#1D3657}
                    @media (prefers-color-scheme:dark){
                        :where(th,td){border-color:#527187}
                        :where(th){background:#203750;color:#F4EEDF}
                    }
                    </style>
                    """
                view.loadHTMLString(policy + source, baseURL: nil)
            }
        }
        func webView(
            _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            if action.navigationType == .linkActivated, action.sourceFrame.isMainFrame,
               !action.shouldPerformDownload, let url=action.request.url,
               WorkMarkdown.permitted(url) || (measured != nil && diagram == nil &&
                   InlineMath.fileIndex(url,count:inlineFiles) != nil) {
                open?(url)
            }
            guard opening, action.navigationType == .other, action.targetFrame?.isMainFrame == true,
                action.sourceFrame.isMainFrame, action.request.url?.absoluteString == "about:blank",
                !action.shouldPerformDownload
            else {
                decisionHandler(.cancel)
                return
            }
            opening = false
            decisionHandler(.allow)
        }
        func webView(
            _ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
            initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void
        ) {
            completionHandler(nil)
        }
    }
    func makeCoordinator() -> Guard { Guard() }
    func makeNSView(context: Context) -> WKWebView {
        Surface(frame: .zero, configuration: Guard.configuration())
    }
    func updateNSView(_ view: WKWebView, context: Context) {
        if context.coordinator.diagram != diagram {context.coordinator.previous=nil}
        context.coordinator.diagram=diagram
        (view as? Surface)?.embedded = measured != nil
        context.coordinator.measured = measured
        context.coordinator.open = open
        context.coordinator.inlineFiles = inlineFiles
        if measured != nil { view.setValue(false, forKey:"drawsBackground") }
        context.coordinator.render(html, in: view)
    }
    static func dismantleNSView(_ view: WKWebView, coordinator: Guard) {
        coordinator.generation = UUID()
        view.stopLoading()
        view.navigationDelegate = nil
        view.uiDelegate = nil
    }
}

struct WorkPreviewSheet: View {
    let html: String
    let english: Bool
    @Environment(\.dismiss) private var dismiss
    var diagram:Bool = false
    @State private var narrow = false
    var body: some View {
        VStack(spacing: 13) {
            HStack(spacing: 14) {
                Label(diagram ? "Mermaid" : (english ? "HTML preview" : "HTML 预览"), systemImage: diagram ? "point.3.connected.trianglepath.dotted" : "globe").font(.headline)
                Spacer()
                Picker("", selection: $narrow) {
                    Image(systemName: "display").tag(false).accessibilityLabel(english ? "Wide" : "桌面宽度")
                    Image(systemName: "iphone").tag(true).accessibilityLabel(english ? "Narrow" : "手机宽度")
                }.labelsHidden().pickerStyle(.segmented).frame(width: 86)
                WorkCopy(text: html, title: english ? "Copy source" : "复制源码")
                Button(english ? "Done" : "完成") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(SheetPrimary())
            }
            Group {
                if diagram {ChatDiagram(source:html,en:english,large:true)}
                else { WorkPreview(html: html) }
            }
                .frame(maxWidth: narrow ? 390 : .infinity, maxHeight: .infinity)
                .clipShape(.rect(cornerRadius: Aizuri.radius))
                .printSurface(Aizuri.field)
            Text(WorkPreview.note(english)).font(.caption).foregroundStyle(Aizuri.secondary)
        }
        .padding(18).frame(minWidth: 560, idealWidth: 820, minHeight: 410, idealHeight: 540)
        .sheetTint()
    }
}
