import SwiftUI
import WebKit

/// A static document stays isolated from the native transcript. It has no bridge to
/// Jarvis, its filesystem tools or the authenticated agents.
struct WorkPreview: NSViewRepresentable {
    let html: String
    static func note(_ en: Bool) -> String {
        en
            ? "Local preview · Scripts, external resources and navigation are off."
            : "本地预览 · 已禁用脚本、外部资源和页面跳转"
    }

    final class Surface: WKWebView {
        // Disable browser actions such as opening a link in another app or saving a resource.
        override func menu(for event: NSEvent) -> NSMenu? { nil }
    }
    @MainActor final class Guard: NSObject, WKNavigationDelegate, WKUIDelegate {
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
        func render(_ source: String, in view: WKWebView) {
            guard previous != source else { return }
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
                    :where(th,td){padding:8px 10px;text-align:start;vertical-align:top;border:1px solid #dde1ec}
                    :where(th){background:#f4f6fb}
                    </style>
                    """
                view.loadHTMLString(policy + source, baseURL: nil)
            }
        }
        func webView(
            _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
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
    @State private var narrow = false
    var body: some View {
        VStack(spacing: 13) {
            HStack(spacing: 14) {
                Label(english ? "HTML preview" : "HTML 预览", systemImage: "globe").font(.headline)
                Spacer()
                Picker("", selection: $narrow) {
                    Image(systemName: "display").tag(false).accessibilityLabel(english ? "Wide" : "桌面宽度")
                    Image(systemName: "iphone").tag(true).accessibilityLabel(english ? "Narrow" : "手机宽度")
                }.labelsHidden().pickerStyle(.segmented).frame(width: 86)
                WorkCopy(text: html, title: english ? "Copy HTML" : "复制 HTML")
                Button(english ? "Done" : "完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            WorkPreview(html: html)
                .frame(maxWidth: narrow ? 390 : .infinity, maxHeight: .infinity)
                .clipShape(.rect(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.11)))
            Text(WorkPreview.note(english)).font(.caption).foregroundStyle(.secondary)
        }
        .padding(18).frame(minWidth: 560, idealWidth: 820, minHeight: 410, idealHeight: 540)
    }
}
