import AppKit
import SwiftUI
import WebKit

/// Exercises the production coordinator, parser and isolated content world.
/// No installed account, clipboard or visible window is involved.
@MainActor enum ReaderChecks {
    private final class Panel: NSPanel {
        override var canBecomeMain: Bool { false }
        override var canBecomeKey: Bool { false }
        override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {}
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    @MainActor private final class Model: ObservableObject {
        @Published var page: ReaderPage
        var events = [ReaderEvent]()
        init(_ page: ReaderPage) { self.page = page }
    }

    private struct Host: View {
        @ObservedObject var model: Model
        var body: some View {
            ReaderSurface(page: model.page, active: true) { model.events.append($0) }
        }
    }

    struct Failure: Error { let issue: String }

    static func run() async throws {
        let fence = String(repeating: "\u{60}", count: 3)
        let sample = """
        ## 本周进度

        重点检查 **长对话** 中的表格、代码和公式 $x^2$。

        | 方向 | 状态 |
        | --- | --- |
        | 用户访谈 | 已完成 |
        | 产品原型 | 评审中 |

        \(fence)python
        def plan(items):
            return sorted(items)
        \(fence)

        最后一个段落。
        """
        let settings = ReaderSettings(en: false, dark: false, points: 14, family: "-apple-system", root: nil, projects: [])
        var activity = ChatActivity()
        var live = ReaderRow(id: "live", text: sample)
        live.turn = activity.id.uuidString
        live.activity = activity
        let rows = (1...12).map { ReaderRow(Entry(user: false, text: sample + String($0))) }
        let model = Model(ReaderPage(session: "A", settings: settings, rows: rows + [live], offset: 12,
                                     highlight: "", jump: nil, fraction: 0.5, bottom: 0))
        let panel = Panel(contentRect: NSRect(x: -20000, y: -20000, width: 840, height: 640),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.alphaValue = 0
        panel.isReleasedWhenClosed = false
        defer { panel.contentView = nil; panel.close() }
        let host = NSHostingView(rootView: Host(model: model))
        host.sizingOptions = []
        host.frame = panel.contentLayoutRect
        panel.contentView = host
        host.layoutSubtreeIfNeeded()
        func readers(_ node: NSView) -> [WKWebView] {
            if let reader = node as? WKWebView { return [reader] }
            return node.subviews.flatMap(readers)
        }
        func waitFor(_ title: String, _ ready: () async throws -> Bool) async throws {
            for _ in 0..<150 {
                if try await ready() { print("PASS reader", title); return }
                try await Task.sleep(for: .milliseconds(40))
            }
            throw Failure(issue: title)
        }
        try await waitFor("opening") { model.events.contains { $0.action == "ready" && $0.value == "A" } }
        guard let web = readers(host).first, readers(host).count == 1, !panel.isVisible else {
            throw Failure(issue: "one offscreen reader")
        }
        func js(_ source: String) async throws -> Bool {
            let setup = """
            const v=document.querySelector('#viewport'), list=document.querySelector('#entries'),
                  last=list.lastElementChild, sel=getSelection(), atEnd=v.scrollTop+v.clientHeight>=v.scrollHeight-1;
            """
            return try await withCheckedThrowingContinuation { continuation in
                web.callAsyncJavaScript(setup + source, arguments: [:], in: nil, in: .defaultClient) { result in
                    continuation.resume(with: result.map { ($0 as? Bool) == true })
                }
            }
        }
        try await waitFor("asynchronous Python highlighting") {
            try await js("""
            const keyword = last.querySelector('.reader-code .hljs-keyword');
            return keyword?.textContent === 'def' &&
                getComputedStyle(keyword).color !== getComputedStyle(keyword.closest('code')).color;
            """)
        }
        guard try await js("""
        if (!atEnd || !last.querySelector('math') || list.children.length!==13) return false;
        globalThis.draft=last;
        const td=last.querySelector('td').firstChild, tail=last.querySelector('.markdown').lastElementChild.querySelector('p').lastChild;
        sel.setBaseAndExtent(td,1,tail,4);
        globalThis.saved=sel.toString();
        v.scrollTop=520;
        return saved.includes('户访谈\\t已完成') && saved.includes('def plan(items):\\n    return sorted(items)') &&
               saved.endsWith('最后一个');
        """) else { throw Failure(issue: "initial pin, math and contiguous table/code selection") }
        try await waitFor("parked") { model.events.last(where: { $0.action == "edge" })?.value == "0" }
        for i in 1...36 {
            model.page.rows[12].text += "\n\n第\(i)段文字。"
            try await Task.sleep(for: .milliseconds(10))
        }
        try await waitFor("stable selection and viewport during streaming") {
            try await js("""
            return last===draft && last.innerText.includes('第36段') && saved===sel.toString() &&
                   +last.querySelector('[data-key=answer]').dataset.retained>0 && Math.abs(v.scrollTop-520)<1;
            """)
        }
        activity.finish(.done)
        model.page.rows[12] = ReaderRow(Entry(user: false, text: model.page.rows[12].text, activity: activity))
        try await waitFor("persisted message reuses the selected nodes") {
            try await js("return last===draft && last.dataset.id!=='live' && saved===sel.toString()")
        }
        _ = try await js("sel.removeAllRanges();v.scrollTop=54;return true")
        try await waitFor("history request") { model.events.contains { $0.action == "earlier" } }
        _ = try await js("globalThis.anchorNode=list.children[1];globalThis.anchorY=anchorNode.getBoundingClientRect().top;return true")
        let more = (1...12).map { ReaderRow(Entry(user: false, text: "早先的消息 \($0)")) }
        model.page.rows.insert(contentsOf: more, at: 0)
        model.page.offset = 0
        try await waitFor("prepend preserves the visible row") {
            try await js("return list.children.length===25 && Math.abs(anchorNode.getBoundingClientRect().top-anchorY)<1.1")
        }
        model.page.bottom += 1
        try await waitFor("return to bottom") { try await js("return atEnd") }
        guard try await js("""
        const buttons = [...last.querySelectorAll('.rc-actions > button, footer > button')];
        const labels = buttons.map(b => b.getAttribute('aria-label'));
        return buttons.length === 6 && labels.every(Boolean) && new Set(labels).size === 6 &&
               buttons.every(b => b.hasAttribute('data-tooltip') && !b.hasAttribute('title'));
        """) else { throw Failure(issue: "distinct code and message tooltips without native duplicates") }
        guard SidebarLink.todos.symbol == MemoryCategory.tasks.icon,
              DeskSymbols.kubai[SidebarLink.todos.symbol] == ReaderIcon.circleCheck.rawValue else {
            throw Failure(issue: "shared Kubai to-do icon for navigation, memory and conversation")
        }
        try await waitFor("Kubai footer actions use the correct glyphs in reading order") {
            try await js("""
            const paths = el => [...el.querySelectorAll('path')].map(p => p.getAttribute('d')).join(' ');
            const actions = [...last.querySelectorAll('footer button')];
            return ['copy','bookmark','circle-check'].every((id, i) => {
                const glyph = document.getElementById('kubai-' + id);
                return glyph && paths(glyph) && paths(actions[i]) === paths(glyph) &&
                       actions[i].dataset.action === ['message','memory','task'][i];
            });
            """)
        }
        guard try await js("""
        return [...last.querySelectorAll('footer button,.rc-actions > button')].every(button => {
            const box = button.getBoundingClientRect(), face = button.querySelector('.press-face');
            const press = face.animate([{transform:'scale(1)'},{transform:'scale(.92)'}],{duration:160,fill:'both'});
            press.pause();
            try {
                return [0,80,160].every(t => {
                    press.currentTime = t;
                    const rect = face.querySelector('rect').getBoundingClientRect();
                    const p = new DOMPoint(12,12).matrixTransform(face.querySelector('path').getScreenCTM());
                    return Math.abs(p.x - rect.x - rect.width/2) < .01 && Math.abs(p.y - rect.y - rect.height/2) < .01 &&
                        Math.abs(p.x - box.x - box.width/2) < .01 && Math.abs(p.y - box.y - box.height/2) < .01;
                });
            } finally { press.cancel(); }
        });
        """) else { throw Failure(issue: "fixed hit target and centered icon throughout press") }
        try await waitFor("message tooltip above the composer") {
            try await js("""
            const button = last.querySelector('button[data-action=message]');
            button.querySelector('svg').dispatchEvent(new PointerEvent('pointerover', {bubbles:true}));
            const hint = document.getElementById('reader-tip');
            if (hint.hidden || hint.textContent !== button.getAttribute('aria-label')) return false;
            const above = hint.getBoundingClientRect().bottom < button.getBoundingClientRect().top;
            button.dispatchEvent(new PointerEvent('pointerout', {bubbles:true}));
            return above && hint.hidden && atEnd;
            """)
        }
        model.page.settings.dark = true
        model.page.settings.points = 17
        model.page.highlight = more[4].id
        model.page.jump = UUID()
        try await waitFor("find, theme and size") {
            try await js("""
            return document.documentElement.classList.contains('dark') && getComputedStyle(v).fontSize==='17px' &&
                list.children[4].hasAttribute('data-match') && !atEnd;
            """)
        }
        try await waitFor("round back-to-bottom button with a centered arrow") {
            try await js("""
            const button = document.getElementById('end'), face = button.querySelector('.press-face');
            const box = button.getBoundingClientRect(), arrow = face.querySelector('svg').getBoundingClientRect();
            const style = getComputedStyle(face);
            return !button.hidden && box.width === box.height && box.width > 0 &&
                style.borderTopLeftRadius === '50%' && parseFloat(style.borderTopWidth) > 0 &&
                Math.abs(arrow.x + arrow.width / 2 - box.x - box.width / 2) < 0.5 &&
                Math.abs(arrow.y + arrow.height / 2 - box.y - box.height / 2) < 0.5;
            """)
        }
        _ = try await js("document.getElementById('end').click();return true")
        try await waitFor("back-to-bottom click reaches the tail and hides the button") {
            try await js("return atEnd && document.getElementById('end').hidden")
        }
        let a = model.page
        var b = ReaderPage(session: "B", settings: settings,
                           rows: [ReaderRow(Entry(user: false, text: "<script>alert(1)</script> Second"))],
                           offset: 0, highlight: "", jump: nil, fraction: 0.5, bottom: 0)
        model.page = b
        try await waitFor("second conversation, inert raw tags") {
            try await js("return !list.querySelector('script') && last.innerText.includes('Second') && list.children.length===1")
        }
        var waiting = ReaderRow(id: "live", text: "正在思考…")
        waiting.waiting = true
        waiting.summarizing = true
        model.page.rows = [waiting]
        try await waitFor("waiting and running indicators pulse eight fixed Kubai strokes") {
            try await js("""
            const reduced = matchMedia('(prefers-reduced-motion:reduce)').matches;
            return ['.working', '.ra-running'].every(selector => {
                const icon = last.querySelector(selector + ' svg');
                if (!icon || getComputedStyle(icon).transform !== 'none') return false;
                const strokes = [...icon.querySelectorAll('path')];
                return strokes.length === 8 && strokes.every((stroke,i) => {
                    const style = getComputedStyle(stroke);
                    if (reduced) return style.animationName === 'none';
                    return style.animationIterationCount === 'infinite' && style.animationDuration === '0.72s' &&
                        Math.abs(parseFloat(style.animationDelay) - (i-8)*.09) < .001 &&
                        style.transform === 'none';
                });
            });
            """)
        }
        model.page = a
        try await waitFor("restore first conversation") { try await js("return list.children.length===25") }
        b.rows = (1...45).map { _ in ReaderRow(Entry(user: false, text: sample + sample)) }
        model.page = b
        try await Task.sleep(for: .milliseconds(8))
        model.page = a
        try await Task.sleep(for: .milliseconds(80))
        try await waitFor("rapid switch returns a visible, current reader") {
            guard web.alphaValue == 1, readers(host).count == 1, readers(host).first === web else { return false }
            return try await js("return list.children.length===25 && !list.innerText.includes('Second')")
        }

        // Select part of the line that is still growing, not just an earlier,
        // already-rendered paragraph. Exercise the actual JS language alias.
        let program = "/* start\nconst hidden = 0;\n*/\n" +
            (1...40).map { "let n\($0) = \($0);\n" }.joined() + "const value = '中"
        b.session = "code"
        b.rows = [ReaderRow(id: "live", text: "\(fence)js\n" + program)]
        model.page = b
        try await waitFor("streaming JavaScript fence") {
            try await js("""
            const code = last.querySelector('.reader-code[data-lang=js] code');
            return code?.textContent.endsWith('中') && !!code.querySelector('.hljs-comment');
            """)
        }
        guard try await js("""
        const block = last.querySelector('.reader-code');
        for (const action of ['more','wrap','numbers','larger']) block.querySelector('[data-code-action='+action+']').click();
        const codeSize = getComputedStyle(block.querySelector('code')).fontSize;
        const walker = document.createTreeWalker(block.querySelector('code').lastElementChild,NodeFilter.SHOW_TEXT);
        while (walker.nextNode()) {
            const i = walker.currentNode.data.indexOf('中');
            if (i < 0) continue;
            const selectedText = walker.currentNode;
            globalThis.codeProbe = {block,selectedText,codeSize,prefix:block.querySelector('.hljs-comment')};
            sel.setBaseAndExtent(selectedText,i,selectedText,i+1);
            break;
        }
        v.scrollTop = 80;
        return sel.toString() === '中' && v.scrollTop === 80 && !block.querySelector('.rc-menu').hidden;
        """) else { throw Failure(issue: "select growing code while code options are open") }
        for fragment in ["文", " <img", " src=x>", " & 🧪", "';", "\nconst end = 9;", "\n\(fence)"] {
            model.page.rows[0].text += fragment
            try await Task.sleep(for: .milliseconds(24))
        }
        try await waitFor("stream keeps the selected code, viewport, wrap, numbers, size and menu") {
            try await js("""
            const {block,selectedText,codeSize,prefix} = globalThis.codeProbe;
            return block.isConnected && block.querySelector('code').textContent.endsWith('const end = 9;') &&
                block.querySelector('.hljs-comment') === prefix &&
                sel.anchorNode === selectedText && sel.toString() === '中' && Math.abs(v.scrollTop - 80) < 1 &&
                !!block.querySelector('.rc-body.wrap:not(.numbered)') && !block.querySelector('.rc-menu').hidden &&
                getComputedStyle(block.querySelector('code')).fontSize === codeSize;
            """)
        }
        _ = try await js("sel.removeAllRanges();return true")
        try await waitFor("multiline syntax, inert markup and exact copy source after deselection") {
            try await js("""
            const {block} = globalThis.codeProbe;
            const code = block.querySelector('code');
            return code.children[1].querySelector('.hljs-comment')?.textContent === 'const hidden = 0;' &&
                !!code.lastElementChild.querySelector('.hljs-keyword') && !code.querySelector('img') &&
                code.querySelector('.hljs-string')?.textContent.includes('中文 <img src=x> & 🧪') &&
                code.textContent === block.dataset.source.trimEnd();
            """)
        }

        let longCode = (1...105).map { "const n\($0) = \($0);" }.joined(separator: "\n")
        b.session = "pages"
        b.rows = [ReaderRow(Entry(user: false, text: """
        \(fence)text
        const x = 1;
        \(fence)

        \(fence)html
        <p>preview</p>
        \(fence)

        \(fence)javascript
        \(longCode)
        \(fence)
        """))]
        model.page = b
        try await waitFor("plain text, HTML preview and folded JavaScript") {
            try await js("""
            const [plain,html,js] = last.querySelectorAll('.reader-code');
            return js?.querySelectorAll('.rc-line').length === 24 && !!js.querySelector('.hljs-keyword') &&
                plain.querySelector('code').textContent === 'const x = 1;' && !plain.querySelector('[class*=hljs-]') &&
                html.dataset.preview === 'preview' && !html.querySelector('[data-code-action=preview]').hidden &&
                html.querySelector('code').textContent === '<p>preview</p>' && !html.querySelector('code p');
            """)
        }
        _ = try await js("""
        const paged = last.querySelector('.reader-code[data-lang=javascript]');
        for (const action of ['fold','next']) paged.querySelector('[data-code-action='+action+']').click();
        return true;
        """)
        try await waitFor("next page highlighted with original line numbers and full source") {
            try await js("""
            const paged = last.querySelector('.reader-code[data-lang=javascript]');
            const code = paged.querySelector('code');
            return code.firstElementChild.dataset.number === '97' && code.children.length === 9 &&
                code.textContent.startsWith('const n97 = 97;') && !!code.querySelector('.hljs-keyword') &&
                paged.dataset.source.startsWith('const n1 = 1;') && paged.dataset.source.trimEnd().endsWith('const n105 = 105;');
            """)
        }

        b.session = "toolbar"
        let wide = String(repeating: "1234567890", count: 12)
        b.rows = [ReaderRow(Entry(user: false, text: "\(fence)text\n\(wide)\nnext\n\(fence)"))]
        model.page = b
        try await waitFor("inset code toolbar, concentric corners and unobstructed selection") {
            try await js("""
            const body = last.querySelector('.rc-body');
            if (body?.querySelector('code')?.textContent !== '\(wide)\\nnext') return false;
            const bar = body.querySelector('.rc-actions'), code = body.querySelector('code');
            const frame = body.getBoundingClientRect(), tools = bar.getBoundingClientRect();
            const inset = tools.top - frame.top;
            const radius = el => parseFloat(getComputedStyle(el).borderTopRightRadius);
            sel.selectAllChildren(code);
            const exact = sel.toString() === code.textContent;
            sel.removeAllRanges();
            return exact && inset > 0 && inset === frame.right - tools.right && tools.bottom < frame.bottom &&
                radius(body) === radius(bar) + inset && code.firstElementChild.getBoundingClientRect().top >= tools.bottom;
            """)
        }

        b.session = "untagged"
        b.rows = (1...20).map { i in
            ReaderRow(Entry(user: false, text: "\(fence)\ndef sample\(i)(s):\n    return len(s) + 20\n\(fence)"))
        }
        model.page = b
        try await waitFor("auto-detect visible code after switching, defer distant history") {
            try await js("""
            return list.childElementCount === 20 && atEnd &&
                last.querySelector('.reader-code[data-lang=""] .hljs-keyword')?.textContent === 'def' &&
                !list.firstElementChild.querySelector('.hljs-keyword');
            """)
        }

        let long = TranscriptQuote.Reference.code(String(repeating: "def f(x): return x + 1\n", count: 48),
                                                   language: "python", by: "Jarvis", english: false)
        b.session = "quote-preview"
        b.quotePreview = true
        b.rows = [ReaderRow(id: "quote", text: long.markdown)]
        model.page = b
        try await waitFor("quote starts at top and supports highlighting, copy and display options") {
            try await js("""
            const block = last?.querySelector('.reader-code[data-lang=python]');
            return !!block?.querySelector('.hljs-keyword') && v.scrollTop === 0 &&
                !!block.querySelector('[data-code-action=copy]') && !!block.querySelector('[data-code-action=more]') &&
                !block.querySelector('[data-code-action=quote]') && !last.querySelector('footer');
            """)
        }
        b.session = "sent-quotes"
        b.quotePreview = false
        var sent = TranscriptQuote.Draft("请解释这两段代码")
        sent.references = [long, .code("<script>alert(1)</script>", language: "html", by: "Jarvis", english: false)]
        let sentRow = Entry(user: true, text: sent.message, attachments: ["<img>.csv", "<img>.csv"],
                            attachmentBookmarks: [Data("PRIVATE_BOOKMARK".utf8), nil])
        b.rows = [ReaderRow(sentRow)]
        model.page = b
        try await waitFor("sent attachments use indexed buttons without exposing bookmarks or parsing their names") {
            try await js("""
            const files = last?.querySelectorAll('button[data-action=attachment]');
            return files?.length === 2 && [...files].every((button, index) =>
                button.dataset.value === String(index) && button.querySelector('span').textContent === '<img>.csv' &&
                !!button.querySelector('svg') && !button.querySelector('img')) &&
                !last.outerHTML.includes('PRIVATE_BOOKMARK') && !last.outerHTML.includes('UFJJVkFURV9CT09LTUFSSw==');
            """)
        }
        try await waitFor("multiple quoted blocks stay separate from the typed message") {
            try await js("""
            return last?.querySelectorAll('details.quoted:not([open]) .reader-code').length === 2 &&
                !last.querySelector('script, [data-code-action=preview]:not([hidden]), [data-code-action=quote]') &&
                last.querySelector('.message-plain').textContent === '请解释这两段代码';
            """)
        }

        b.session = "message-actions"
        b.rows = [
            ReaderRow(Entry(user: true, text: "第一条提问")),
            ReaderRow(Entry(user: false, text: "第一条回复")),
            ReaderRow(Entry(user: true, text: "继续")),
            ReaderRow(id: "live", text: "正在处理")
        ]
        model.page = b
        try await waitFor("only the latest saved message shows actions during streaming") {
            try await js("""
            const bars = [...list.querySelectorAll('article>footer')];
            return bars.length === 3 && bars.every((bar,i) => {
                const style = getComputedStyle(bar);
                return bar.offsetHeight > 0 && style.opacity === (i === 2 ? '1' : '0') &&
                    (style.pointerEvents === 'none') === (i !== 2);
            });
            """)
        }
        b.rows[3] = ReaderRow(Entry(user: false, text: "新的回复"))
        model.page = b
        try await waitFor("actions follow the new reply without collapsing earlier footers") {
            try await js("""
            const bars = [...list.querySelectorAll('article>footer')];
            return bars.length === 4 && bars.every((bar,i) =>
                bar.offsetHeight === bars[3].offsetHeight && getComputedStyle(bar).opacity === (i === 3 ? '1' : '0'));
            """)
        }
        try await waitFor("revealing message actions keeps timestamps and icons fixed") {
            try await js("""
            const bars = [...list.querySelectorAll('article>footer')];
            const positions = bar => [...bar.querySelectorAll('time,button,svg path')].map(el => {
                const {x,y,width,height} = el.getBoundingClientRect();
                return [x,y,width,height].join(',');
            }).join('|');
            // This panel never becomes key or receives mouse events. Drive the
            // same hover selectors with a class in this isolated document.
            const rules = [...document.styleSheets[0].cssRules]
                .filter(r => r.selectorText?.includes(':hover')).map(r => [r,r.selectorText]);
            try {
                for (const [rule,selector] of rules) rule.selectorText = selector.replaceAll(':hover','.test-hover');
                return bars.slice(0,2).every(bar => {
                    const before = positions(bar), row = bar.parentElement;
                    row.classList.add('test-hover');
                    const visible = getComputedStyle(bar).opacity === '1' && !bar.getAnimations().length;
                    const stable = [...bar.querySelectorAll('button')].every(button => {
                        button.classList.add('test-hover');
                        const fixed = positions(bar) === before;
                        button.classList.remove('test-hover');
                        return fixed;
                    });
                    row.classList.remove('test-hover');
                    return visible && stable && getComputedStyle(bar).opacity === '0' && positions(bar) === before;
                });
            } finally {
                for (const [rule,selector] of rules) rule.selectorText = selector;
            }
            """)
        }

        var run = AgentLaunch(id: UUID(), parent: UUID(), chat: UUID(), profile: "fixture",
                              question: UUID(), round: 1, request: nil, signature: "test",
                              provider: WorkAgent.codex.rawValue, directory: URL(fileURLWithPath: "/tmp"),
                              level: "read", text: "核对资料")
        var agentRow = ReaderRow(id: "agents", text: "")
        agentRow.live = false
        agentRow.agents = [ReaderAgent(run, en: false, preview: "检查 <img>")]
        b.session = "agents"
        b.rows = [ReaderRow(id: "live", text: "正在处理"), agentRow]
        model.page = b
        try await waitFor("running agent has a separate, escaped progress card") {
            try await js("""
            const card = last?.querySelector('.ra-agents');
            return card?.textContent.includes('检查 <img>') && !card.querySelector('img') &&
                !!card.querySelector('[data-action=agent]') && !!card.querySelector('[data-action=stopAgent]');
            """)
        }
        guard try await js("""
        for (const action of ['agent', 'stopAgent']) {
            const button = last.querySelector('[data-action='+action+']');
            if (button.closest('article')?.dataset.id !== 'agents' ||
                button.dataset.value !== '\(run.id.uuidString)') return false;
            button.click();
        }
        return true;
        """) else { throw Failure(issue: "agent actions must identify the run and its row") }
        run.status = .succeeded
        run.finished = Date()
        agentRow.agents = [ReaderAgent(run, en: false)]
        agentRow.summarizing = true
        model.page.rows[1] = agentRow
        try await waitFor("finished agent keeps details and drops its stop action during synthesis") {
            try await js("""
            return last?.textContent.includes('正在汇总结果') && !!last.querySelector('[data-action=agent]') &&
                !last.querySelector('[data-action=stopAgent]') && !last.textContent.includes('检查 <img>');
            """)
        }
        guard !model.events.contains(where: { $0.action == "agent" || $0.action == "stopAgent" }) else {
            throw Failure(issue: "untrusted clicks must not trigger agent actions")
        }
    }
}
