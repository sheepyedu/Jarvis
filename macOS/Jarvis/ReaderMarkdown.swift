import SwiftUI

/// Only the structure comes from these templates. Markdown, including any
/// raw tags, stays text. Navigation and file access are handled by the app.
enum ReaderMarkdown {
    static func render(_ blocks: [WorkMarkdown.Block], en: Bool, streaming: Bool, quoted: Bool = false) -> String {
        var output = ""
        for block in blocks {
            if Task.isCancelled { return "" }
            let kind: String
            var body: String
            switch block.content {
            case .prose(let value, let level):
                if (1...6).contains(level) {
                    kind = "md-h\(level)"
                    body = "<h\(level) class=\"md-heading\">\(inline(value, quoted: quoted))</h\(level)>"
                } else {
                    kind = "md-text"
                    body = "<p class=\"md-paragraph\">\(inline(value, quoted: quoted))</p>"
                }
            case .snippet(let snippet):
                kind = "md-code"
                body = ReaderCode.render(snippet, en: en, streaming: streaming, quoted: quoted)
            case .table(let table):
                kind = "md-grid"
                body = renderTable(table, en: en, quoted: quoted)
            case .literal(let source):
                kind = "md-source"
                body = sourcePages(source, en: en)
            case .rule:
                kind = "md-rule"
                body = "<hr>"
            }
            let nest = block.nest
            if nest.quote {
                let callout = nest.callout.map { "<strong class=\"md-callout\">\($0.title(en))</strong>" } ?? ""
                body = "<blockquote class=\"md-quote \(nest.callout?.rawValue ?? "")\">\(callout)\(body)</blockquote>"
            }
            if let marker = nest.marker {
                let depth = min(7, max(0, nest.depth - 1))
                let inset = "style=\"margin-inline-start:\(Double(depth) * 1.5)em\""
                switch marker {
                case .bullet:
                    let nested = depth == 0 ? "" : " nested"
                    body = "<ul class=\"md-list\(nested)\" \(inset)><li>\(body)</li></ul>"
                case .ordinal(let start):
                    body = "<ol class=\"md-list\" start=\"\(start)\" \(inset)><li>\(body)</li></ol>"
                case .task(let done):
                    let icon = done ? "☑" : "☐"
                    body = "<div class=\"md-list md-task\" \(inset)><span class=\"md-check\">\(icon)</span>\(body)</div>"
                case .continuation:
                    body = "<div class=\"md-list\" \(inset)>\(body)</div>"
                }
            }
            output += "<div class=\"md-block \(kind)\" data-key=\"block-\(block.id)\">\(body)</div>"
        }
        return output
    }

    private static func inline(_ value: AttributedString, quoted: Bool) -> String {
        // InlineMath owns the private attribute that distinguishes math from
        // escaped dollar signs and inline code. Keep one segment per run.
        let math = InlineMath.contains(value) ? InlineMath.parts(value) : []
        var result = ""
        for (index, run) in value.runs.enumerated() {
            let raw = String(value[run.range].characters)
            var text = ReaderHTML.escape(raw)
            if !math.isEmpty, let display = math[index].display {
                let style = display ? "md-math md-equation" : "md-math"
                result += "<span class=\"\(style)\" data-managed=\"true\" data-tex=\"\(text)\">\(text)</span>"
                continue
            }
            let intent = run.inlinePresentationIntent ?? []
            if run.font != nil { text = "<code class=\"md-inline\">\(text)</code>" }
            if intent.contains(.stronglyEmphasized) { text = "<strong>\(text)</strong>" }
            if intent.contains(.emphasized) { text = "<em>\(text)</em>" }
            if run.swiftUI.strikethroughStyle != nil { text = "<del>\(text)</del>" }
            // Quoted text keeps its formatting, but never inherits the
            // original message's file, thumbnail or navigation actions.
            if quoted { result += text; continue }
            if let source = run[ChatImageSource.self] {
                if let file = TranscriptFile.parse(source), file.previewable {
                    text = link("image", source, text)
                } else if let url = URL(string: source), WorkMarkdown.permitted(url) {
                    text = link("link", source, text)
                }
            } else if let source = run[ChatFileSource.self], TranscriptFile.parse(source) != nil {
                text = link("file", source, text)
            } else if let url = run.link, WorkMarkdown.permitted(url) {
                text = link("link", url.absoluteString, text)
            }
            result += text
        }
        return result
    }

    private static func link(_ action: String, _ value: String, _ body: String) -> String {
        let style = action == "link" ? "md-link" : "md-link md-\(action)"
        return "<a class=\"\(style)\" role=\"link\" tabindex=\"0\" data-action=\"\(action)\" data-value=\"\(ReaderHTML.escape(value))\">\(body)</a>"
    }

    private static func renderTable(_ table: WorkMarkdown.Table, en: Bool, quoted: Bool) -> String {
        guard let header = table.rows.first, !header.isEmpty else { return "" }
        let aligns = table.alignments.map { alignment -> String in
            switch alignment {
            case .right: return " class=\"md-right\""
            case .center: return " class=\"md-center\""
            default: return ""
            }
        }
        func row(_ cells: [AttributedString], heading: Bool = false) -> String {
            let tag = heading ? "th" : "td"
            let scope = heading ? " scope=\"col\"" : ""
            var line = "<tr>"
            for (column, cell) in cells.enumerated() {
                let align = aligns.indices.contains(column) ? aligns[column] : ""
                line += "<\(tag)\(scope)\(align)>\(inline(cell, quoted: quoted))</\(tag)>"
            }
            return line + "</tr>"
        }
        // Match WorkTable's row budget. Keep the header in place as users
        // page through the body, without reloading the message or the page.
        let step = max(8, min(60, 240 / header.count))
        let groups = max(1, (table.rows.count - 1 + step - 1) / step)
        var html = "<div class=\"md-table-scroll\"><table class=\"md-table\"><thead>\(row(header, heading: true))</thead>"
        for group in 0..<groups {
            let start = 1 + group * step
            let end = min(table.rows.count, start + step)
            html += "<tbody data-md-page=\"\(group)\"\(group == 0 ? "" : " hidden")>"
            for index in start..<end {
                if Task.isCancelled { return "" }
                html += row(table.rows[index])
            }
            html += "</tbody>"
        }
        html += "</table></div>"
        return paged(html, count: groups, table: true, en: en)
    }

    private static func sourcePages(_ source: String, en: Bool) -> String {
        var start = source.startIndex
        var count = 0
        var html = ""
        while start < source.endIndex {
            if Task.isCancelled { return "" }
            let end = source.index(start, offsetBy: 8192, limitedBy: source.endIndex) ?? source.endIndex
            let page = ReaderHTML.escape(String(source[start..<end]))
            html += "<div class=\"md-literal\" data-md-page=\"\(count)\"\(count == 0 ? "" : " hidden")>\(page)</div>"
            start = end
            count += 1
        }
        return paged(html, count: count, table: false, en: en)
    }

    private static func paged(_ html: String, count: Int, table: Bool, en: Bool) -> String {
        guard count > 1 else { return html }
        let back = table ? (en ? "Previous rows" : "上一组") : (en ? "Previous" : "上一页")
        let next = table ? (en ? "Next rows" : "下一组") : (en ? "Next" : "下一页")
        let nav = """
        <div class="md-pager">
          <button type="button" data-md-step="-1" disabled>\(back)</button>
          <span aria-live="polite">1 / \(count)</span>
          <button type="button" data-md-step="1">\(next)</button>
        </div>
        """
        return "<div class=\"md-pages\" data-page=\"0\" data-count=\"\(count)\">" + (table ? html + nav : nav + html) + "</div>"
    }
}

extension ReaderMarkdown {
    static let css = #"""
    .markdown {
        display: flow-root;
        min-width: 0;
        line-height: 1.5;
        overflow-wrap: anywhere;
        cursor: text;
        -webkit-user-select: text;
        user-select: text;
    }
    /* Block margins collapse to the larger of their neighbors. Heading
       margins use the body type size, independent of the heading font. */
    .md-block { margin: .25em 0; min-width: 0; }
    .md-block:has(> .md-list):has(+ .md-block > .md-list) { margin-block-end: 0; }
    .md-block:has(> .md-list) + .md-block:has(> .md-list) { margin-block-start: 0; }
    .md-block.md-grid, .md-block.md-code, .md-block.md-rule { margin-block: 1em; }
    .md-block.md-h1 { margin-block: 1.75em .875em; }
    .md-block.md-h2 { margin-block: 1.5em .75em; }
    .md-block.md-h3 { margin-block: 1.25em .625em; }
    .md-block:is(.md-h4,.md-h5,.md-h6) { margin-block: 1em .5em; }
    .markdown > .md-block:first-child { margin-block-start: 0; }
    .markdown > .md-block:last-child { margin-block-end: 0; }
    .md-heading, .md-paragraph, .md-list, .md-table :is(th,td), .md-literal {
        margin: 0;
        white-space: pre-wrap;
    }
    .md-heading { font-size: 1em; font-weight: 650; line-height: 1.35; text-wrap: balance; }
    h1.md-heading { font-size: 1.57em; font-weight: 700; }
    h2.md-heading { font-size: 1.29em; }
    h3.md-heading { font-size: 1.14em; }
    .md-rule hr { border: 0; border-top: 1px solid var(--line); margin: 0; }
    .md-list { padding-inline-start: 1.8em; white-space: normal; }
    .md-list li { padding-inline-start: .15em; }
    ul.md-list { list-style-type: disc; }
    ul.md-list.nested { list-style-type: circle; }
    .md-task { position: relative; }
    .md-check { position: absolute; inset-inline-start: .25em; top: 0; }
    .md-quote {
        --stripe: var(--muted);
        margin: 0;
        border-inline-start: 3px solid var(--stripe);
        padding: .45em .9em;
        background: var(--soft);
        border-radius: 0 8px 8px 0;
    }
    .md-quote.note { --stripe: var(--accent); }
    .md-quote.tip { --stripe: #23894f; }
    .md-quote.important { --stripe: #705ac8; }
    .md-quote.warning { --stripe: #ba6800; }
    .md-quote.caution { --stripe: #cc3d38; }
    .md-callout { display: block; margin-bottom: .25em; color: var(--stripe); }
    :root.dark .md-callout { color: color-mix(in srgb, var(--stripe), white 35%); }
    .md-inline {
        font: .94em/1 ui-monospace, Menlo, monospace;
        background: var(--soft);
        border-radius: 4px;
        padding: .11em .32em;
        -webkit-box-decoration-break: clone;
    }
    .md-link { color: var(--accent); cursor: pointer; text-decoration: underline; text-underline-offset: .18em; }
    .md-link:hover { text-decoration-thickness: 1.5px; }
    .md-image img { display: block; max-width: 100%; max-height: 24em; object-fit: contain; border-radius: 10px; }
    .md-math math { font-size: 1.1em; }
    .md-equation { display: block; overflow-x: auto; padding-block: .5em; }
    .md-table-scroll {
        overflow-x: auto;
        max-width: 100%;
        border: 1px solid var(--line);
        border-radius: 12px;
        scrollbar-width: thin;
        scrollbar-color: var(--muted) transparent;
    }
    .md-table { width: 100%; border-spacing: 0; font: inherit; font-variant-numeric: tabular-nums; }
    .md-table :is(th,td) {
        min-width: 7em;
        padding: 9px 12px;
        text-align: start;
        vertical-align: top;
        box-sizing: border-box;
    }
    .md-table th { font-weight: 600; background: var(--soft); }
    .md-table td { border-top: 1px solid var(--line); }
    .md-table .md-right { text-align: right; }
    .md-table .md-center { text-align: center; }
    .md-table tbody tr:nth-child(even) { background: color-mix(in srgb, var(--fg) 2.2%, transparent); }
    .md-pages [data-md-page][hidden] { display: none; }
    .md-pager {
        display: flex;
        gap: 12px;
        align-items: center;
        justify-content: flex-end;
        color: var(--muted);
        font-size: .91em;
        font-variant-numeric: tabular-nums;
        margin-block: .45em;
        -webkit-user-select: none;
        user-select: none;
        cursor: default;
    }
    .md-pager button { font: inherit; border: 0; background: none; color: var(--fg); padding: 4px 8px; border-radius: 6px; cursor: pointer; }
    .md-pager button:enabled:hover { background: var(--soft); }
    .md-pager button:disabled { opacity: .4; cursor: default; }
    """#

    static let js = #"""
    {
        function mdPage(group, step) {
            const total = Number(group.dataset.count);
            const index = Math.max(0, Math.min(total - 1, Number(group.dataset.page || 0) + step));
            group.dataset.page = String(index);
            for (const page of group.querySelectorAll('[data-md-page]')) {
                page.hidden = Number(page.dataset.mdPage) !== index;
            }
            const bar = group.querySelector('.md-pager');
            bar.querySelector('[data-md-step="-1"]').disabled = index === 0;
            bar.querySelector('[data-md-step="1"]').disabled = index + 1 === total;
            const label = bar.querySelector('span');
            const text = (index + 1) + ' / ' + total;
            if (label.textContent !== text) label.textContent = text;
        }
        document.addEventListener('click', event => {
            const step = event.target.closest('button[data-md-step]');
            if (!step || step.disabled) return;
            const group = step.closest('.md-pages');
            mdPage(group, Number(step.dataset.mdStep));
            if (group.getBoundingClientRect().top < 0) group.scrollIntoView({block: 'start'});
        });

        const typeset = new WeakMap();
        function mdMath(node) {
            const raw = node.dataset.tex;
            if (typeset.get(node) === raw || !globalThis.katex) return;
            typeset.set(node, raw);
            const size = raw.startsWith('$$') || raw.startsWith('\\') ? 2 : 1;
            const tex = raw.slice(size, -size);
            if (tex.length <= 16384 && new TextEncoder().encode(tex).length <= 16384) {
                try {
                    globalThis.katex.render(tex, node, {
                        displayMode: node.classList.contains('md-equation'),
                        output: 'mathml', trust: false, throwOnError: true, maxExpand: 500, maxSize: 20
                    });
                    return;
                } catch { /* Incomplete TeX stays selectable during streaming. */ }
            }
            node.textContent = raw;
        }
        afterPatch(root => {
            if (root.matches?.('.md-pages')) mdPage(root, 0);
            if (root.matches?.('.md-math')) mdMath(root);
            for (const group of root.querySelectorAll('.md-pages')) mdPage(group, 0);
            for (const node of root.querySelectorAll('.md-math')) mdMath(node);
        });
    }
    """#
}
