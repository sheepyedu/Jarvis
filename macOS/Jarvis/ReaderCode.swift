import Foundation

/// Each code block owns its paging and display state in the shared reader.
/// Neither syntax highlighting nor previews execute code in the transcript.
enum ReaderCode {
    static func render(_ snippet: WorkMarkdown.Snippet, en: Bool, streaming: Bool, quoted: Bool = false) -> String {
        let raw = snippet.code
        // Preserve CRLF through the HTML parser for copy and quote actions.
        let source = (ReaderHTML.escape(raw) as NSString).replacingOccurrences(of: "\r", with: "&#13;")
        let language = ReaderHTML.escape(snippet.language)
        let preview = snippet.supportsPreview && !streaming && !quoted ? (snippet.diagram ? "diagram" : "preview") : ""
        let reply = quoted ? "" : #"<button class="reader-action" data-code-action="quote">\#(ReaderHTML.actionIcon(.reply))</button>"#
        let unfinished = !snippet.closed && (snippet.html || snippet.diagram)
        let display = raw.last?.isNewline == true ? String(raw.dropLast()) : raw
        let lines = display.split(maxSplits: 24, omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let fold = !quoted && (!streaming || raw.utf8.count > 32768) && lines.count > 24
        // CodeSlice respects grapheme boundaries. Only the visible page will
        // be tokenized. The DOM indexes its text in UTF-16 code units.
        var pages = ["0:1"]
        if display.utf8.count > 8192 || lines.count > 24 {
            var cursor = 0, offset = 0, line = 1
            while true {
                let page = CodeSlice(display, start: cursor)
                guard let next = page.next, next > cursor else { break }
                offset += page.text.utf16.count
                line += page.text.lazy.filter(\.isNewline).count
                pages.append("\(offset):\(line)")
                cursor = next
            }
        }
        return """
            <section class="reader-code" data-managed="true" data-lang="\(language)" data-source="\(source)" \
            data-pages="\(pages.joined(separator: ","))" data-fold="\(fold)" data-en="\(en)" \
            data-preview="\(preview)" data-unfinished="\(unfinished)" data-streaming="\(streaming && !snippet.closed)">
            <div class="rc-body">
            <div class="rc-actions" role="group">
              \(reply)
              <button class="reader-action" data-code-action="copy">\(ReaderHTML.actionIcon(.copy))\(ReaderHTML.actionIcon(.check))</button>
              <button class="reader-action" data-code-action="more" aria-expanded="false">\(ReaderHTML.actionIcon(.sliders))</button>
              <div class="rc-menu" hidden>
                <button data-code-action="wrap" role="switch" aria-checked="false"></button>
                <button data-code-action="numbers" role="switch" aria-checked="true"></button>
                <div class="rc-size">
                  <button class="reader-action" data-code-action="smaller">\(ReaderHTML.actionIcon(.minus))</button>
                  <button data-code-action="reset"></button>
                  <button class="reader-action" data-code-action="larger">\(ReaderHTML.actionIcon(.plus))</button>
                </div>
              </div>
            </div>
            <div class="rc-info" hidden><button data-code-action="preview"></button><span></span></div>
            <pre><code></code></pre>
            <div class="rc-foot" hidden>
              <button data-code-action="fold"></button>
              <span class="rc-pages">
                <button class="reader-action" data-code-action="prev">\(ReaderHTML.actionIcon(.chevronLeft))</button>
                <span></span>
                <button class="reader-action" data-code-action="next">\(ReaderHTML.actionIcon(.chevronRight))</button>
              </span>
            </div>
            </div>
            </section>
            """
    }

    static let css = #"""
    .reader-code {
        --rc-radius:14px; --rc-inset:5px;
        --rc-tools-width:calc(3 * var(--action-side) + 8px); --rc-tools-height:calc(var(--action-side) + 8px);
        --rc-key:#b51220; --rc-type:#1453ae; --rc-function:#b94300; --rc-string:#7040d7; --rc-comment:#66716c;
        min-width:0; max-width:100%; position:relative; cursor:text;
    }
    :root.dark .reader-code {
        --rc-key:#ff8b91; --rc-type:#8cbdff; --rc-function:#ffb476; --rc-string:#c8aaff; --rc-comment:#a4b5b0;
    }
    :is(.quote-preview,.quoted) .reader-code {--rc-tools-width:calc(2 * var(--action-side) + 8px)}
    .rc-body {border:1px solid var(--line); border-radius:var(--rc-radius); background:var(--surface); min-width:0}
    .reader-code .rc-body pre {
        overflow-x:auto; margin:0; padding:11px 14px 0; border:0; border-radius:calc(var(--rc-radius) - 1px); background:none;
        font:inherit; line-height:1.58; scrollbar-width:thin;
    }
    .reader-code .rc-body pre code {
        font-family:ui-monospace,Menlo,monospace; font-size:var(--rc-size, .93em);
        line-height:1.58; font-variant-ligatures:none; font-weight:400;
        letter-spacing:normal; background:none; color:var(--fg); white-space:pre-wrap;
        padding:0 0 11px; border:0; display:block; box-sizing:border-box; tab-size:4;
        width:100%; word-break:normal; overflow-wrap:normal;
    }
    /* Reserve the toolbar corner even before hover. An unwrapped line that
       doesn't fit starts below it. The rest of the block gets the full width. */
    .rc-info[hidden]+pre code::before {
        content:""; float:right; width:var(--rc-tools-width); height:calc(var(--rc-tools-height) - 4px); pointer-events:none;
    }
    .reader-code .rc-body:not(.wrap) pre {padding-right:0}
    .rc-body:not(.wrap) .rc-line {white-space:pre; display:inline-block; padding-right:14px}
    .reader-code .rc-body.wrap pre code {
        white-space:break-spaces; overflow-wrap:anywhere;
    }
    .reader-code .rc-body.numbered pre code {padding-left:var(--rc-gutter)}
    .reader-code .numbered .rc-line::before {
        content:attr(data-number); display:inline-block; vertical-align:baseline; text-align:right;
        color:var(--muted); opacity:.72; font-style:normal;
        margin-left:calc(0px - var(--rc-gutter)); width:calc(var(--rc-gutter) - 1.5em); margin-right:1.5em;
        -webkit-user-select:none; user-select:none; cursor:default;
    }
    .reader-code :is(.hljs-keyword,.hljs-selector-tag,.hljs-name,.hljs-literal,.hljs-meta,.hljs-doctag,.hljs-deletion) {color:var(--rc-key)}
    .reader-code :is(.hljs-type,.hljs-attr,.hljs-attribute,.hljs-variable,.hljs-selector-class,.hljs-selector-id,.hljs-title.class_) {color:var(--rc-type)}
    .reader-code :is(.hljs-title,.hljs-built_in,.hljs-number,.hljs-property,.hljs-symbol,.hljs-section) {color:var(--rc-function)}
    .reader-code :is(.hljs-string,.hljs-regexp,.hljs-link,.hljs-addition,.hljs-template-variable) {color:var(--rc-string)}
    .reader-code :is(.hljs-comment,.hljs-quote) {color:var(--rc-comment);font-style:italic}
    .rc-actions,.rc-menu,.rc-foot,.rc-info {
        font:500 13px/1.3 -apple-system,system-ui,sans-serif;
        -webkit-user-select:none; user-select:none; cursor:default; color:var(--muted);
    }
    .rc-actions,.rc-menu {
        background:var(--surface); border:1px solid var(--line);
        box-shadow:0 3px 14px rgb(0 0 0 / .08),0 1px 2px rgb(0 0 0 / .05);
        position:absolute; padding:3px; box-sizing:border-box;
    }
    .rc-actions {
        top:var(--rc-inset); right:var(--rc-inset); border-radius:calc(var(--rc-radius) - var(--rc-inset));
        width:var(--rc-tools-width); display:flex; align-items:center; z-index:5;
        opacity:0; pointer-events:none; transition:opacity .12s ease;
    }
    .rc-info,.rc-info[hidden]+pre {min-height:calc(var(--rc-tools-height) + 2 * var(--rc-inset) - 2px)}
    .reader-code:hover .rc-actions,.rc-actions:has(:focus-visible),.rc-actions:has([aria-expanded=true]) {
        opacity:1; pointer-events:auto;
    }
    .reader-code:has([aria-expanded=true]) {z-index:10}
    .reader-code [hidden],.rc-actions [data-code-action=copy]:not(.rc-copied) svg + svg,
    .rc-actions .rc-copied svg:first-child {display:none}
    .rc-actions .rc-copied svg {color:#2bb75b}
    .reader-code button:not(.reader-action) {
        display:flex; align-items:center; justify-content:center; color:inherit; background:none;
        border:0; border-radius:7px; height:28px; padding:0 8px; font:inherit; cursor:pointer; white-space:nowrap;
    }
    .reader-code button:not(.reader-action):enabled:hover {color:var(--fg);background:var(--soft)}
    .reader-code button:disabled {opacity:.42;cursor:default}
    .reader-code button:focus-visible {outline:2px solid var(--accent);outline-offset:-2px}
    .rc-menu {
        color:var(--fg); right:0; top:100%; width:202px; padding:5px; border-radius:14px;
        animation:rc-open .12s ease-out; transform-origin:top right;
    }
    .rc-menu.above {top:auto; bottom:100%; transform-origin:bottom right}
    @keyframes rc-open {from {opacity:0; transform:scale(.975)} to {opacity:1; transform:scale(1)}}
    .rc-menu button[role=switch] {width:100%; height:32px; justify-content:space-between}
    .rc-menu button[role=switch]::before {content:attr(aria-label)}
    .rc-menu button[role=switch]::after {
        content:""; border-radius:8px; width:26px; height:16px;
        background:radial-gradient(circle at 8px 8px,white 5.5px, transparent 6.25px) color-mix(in srgb, var(--fg) 11%, transparent);
    }
    .rc-menu button[aria-checked=true]::after {
        background:radial-gradient(circle at 18px 8px,white 5.5px, transparent 6.25px) var(--accent);
    }
    .rc-size,.rc-info,.rc-foot,.rc-pages {display:flex; align-items:center; gap:4px}
    .rc-size {border-top:1px solid var(--line);padding-top:5px;margin-top:4px;justify-content:space-between}
    .rc-foot,.rc-info {padding:4px 6px; font-size:12px}
    .rc-info {padding-inline:12px calc(var(--rc-tools-width) + 12px); justify-content:space-between; border-bottom:1px solid var(--line)}
    .rc-foot {border-top:1px solid var(--line);flex-wrap:wrap}
    .rc-pages {margin-inline-start:auto;font-variant-numeric:tabular-nums}
    @media(prefers-reduced-motion:reduce){.rc-actions {transition:none}.rc-menu {animation:none}}
    """#

    // Only trusted app resources go into the worker program. Message text
    // travels separately via structured clone, never as executable script.
    private static let workerSource: String = {
        var scripts: [String] = []
        for file in ["highlight.min", "worker"] {
            guard let url = Bundle.main.url(forResource: file, withExtension: "js", subdirectory: "Highlight"),
                  let script = try? String(contentsOf: url, encoding: .utf8) else { return "null" }
            scripts.append(script)
        }
        guard let json = try? JSONEncoder().encode(scripts.joined(separator: "\n;\n")) else { return "null" }
        return String(decoding: json, as: UTF8.self)
    }()

    static let js = #"""
    (()=>{
        const states = new WeakMap();
        const source = \#(workerSource);
        const queue = new Set();
        let worker, active, watchdog, unavailable = !source;

        function selectedRange() {
            const selection = window.getSelection();
            return selection && !selection.isCollapsed && selection.rangeCount ? selection.getRangeAt(0) : null;
        }

        function paint(node, line, tokens, selection) {
            if (line.tokens.length === tokens.length && tokens.every((v,i) => v === line.tokens[i])) return;
            if (selection?.intersectsNode(node)) {
                line.pending = tokens;
                node.parentElement.dataset.pendingColor = '';
                return;
            }
            const parts = document.createDocumentFragment();
            let cursor = 0;
            for (let i=0; i<tokens.length; i+=3) {
                const start = tokens[i], end = tokens[i+1];
                if (start > cursor) parts.append(line.text.slice(cursor,start));
                const span = document.createElement('span');
                span.className = tokens[i+2];
                span.textContent = line.text.slice(start,end);
                parts.append(span);
                cursor = end;
            }
            if (cursor < line.text.length) parts.append(line.text.slice(cursor));
            node.replaceChildren(parts);
            line.tokens = tokens;
        }

        document.addEventListener('selectionchange', () => {
            if (!window.getSelection().isCollapsed) return;
            for (const content of document.querySelectorAll('.reader-code code[data-pending-color]')) {
                delete content.dataset.pendingColor;
                const state = states.get(content.closest('.reader-code'));
                state?.lines.forEach((line,i) => {
                    if (line.pending) {
                        paint(content.children[i],line,line.pending,null);
                        line.pending = null;
                    }
                });
            }
        });

        // One worker per reader, one in-flight page and at most one queued
        // update per nearby block. A stale result cannot repaint a newer page.
        function finish(result) {
            clearTimeout(watchdog);
            const {code,state,revision} = active;
            active = null;
            if (code.isConnected && state.revision === revision) {
                state.dirty = false;
                if (result?.detected != null) state.detected = result.detected;
                const selection = selectedRange();
                const content = code.querySelector('code');
                state.lines.forEach((line,i) => paint(content.children[i],line,result?.tokens?.[i] ?? [],selection));
            }
            drain();
        }

        function drain() {
            if (active || unavailable || !queue.size) return;
            for (const code of queue) {
                queue.delete(code);
                const state = states.get(code);
                if (!code.isConnected || !state.near || !state.dirty) continue;
                if (!worker) {
                    const url = URL.createObjectURL(new Blob([source], {type:'text/javascript'}));
                    try {
                        worker = new Worker(url);
                    } catch {
                        unavailable = true;
                        queue.clear();
                        return;
                    } finally { URL.revokeObjectURL(url); }
                    worker.onmessage = event => {
                        if (event.currentTarget === worker && active) finish(event.data);
                    };
                    worker.onerror = event => {
                        if (event.currentTarget !== worker) return;
                        unavailable = true;
                        worker.terminate();
                        queue.clear();
                        if (active) finish(null);
                    };
                }
                active = {code,state,revision:state.revision};
                state.lastJob = performance.now();
                worker.postMessage({lines:state.lines.map(line => line.text),lang:state.lang,detected:state.detected});
                // Bound pathological grammars without blocking scrolling or subsequent snippets.
                watchdog = setTimeout(() => {
                    worker.terminate();
                    worker = null;
                    finish(null);
                }, 1500);
                return;
            }
        }

        function schedule(code,state) {
            if (!state.near || unavailable || !state.dirty) return;
            if (state.live) {
                const wait = state.lastJob + 100 - performance.now();
                if (wait > 0) {
                    state.colorTimer ??= setTimeout(() => {
                        state.colorTimer = null;
                        schedule(code,state);
                    },wait);
                    return;
                }
            }
            queue.add(code);
            drain();
        }

        const margin = 300;
        const visibility = new IntersectionObserver(changes => {
            for (const {target:code,isIntersecting} of changes) {
                const state = states.get(code);
                state.near = isIntersecting;
                if (isIntersecting) schedule(code,state);
                else queue.delete(code);
            }
        }, {root:viewport,rootMargin:margin+'px 0px'});

        // WebKit may defer the first intersection notification after a
        // conversation switch. Check new blocks once, after apply() restores
        // the scroll position. Subsequent updates only use the observer.
        function observe(code,state) {
            visibility.observe(code);
            queueMicrotask(() => {
                if (state.near != null || !code.isConnected || unavailable) return;
                const rect = code.getBoundingClientRect();
                const bounds = viewport.getBoundingClientRect();
                state.near = rect.height > 0 && rect.bottom >= bounds.top-margin && rect.top <= bounds.bottom+margin;
                schedule(code,state);
            });
        }

        function renderLines(code, state, lines, first, lang, live) {
            const content = code.querySelector('code');
            const reset = state.lang !== lang || state.first !== first;
            let changed = reset || state.lines.length !== lines.length || state.live !== live;
            if (reset || state.live !== live) state.detected = null;
            for (let i=0; i<lines.length; i++) {
                const old = state.lines[i], text = lines[i];
                if (!reset && old?.text === text) continue;
                changed = true;
                let node = content.children[i];
                if (!node) {
                    node = document.createElement('span');
                    node.className = 'rc-line';
                    if (i) content.append('\n');
                    content.append(node);
                }
                node.dataset.number = first+i;
                // Append raw text immediately. Do not detach an active selection,
                // or throw away the already colored prefix while a line grows.
                if (!reset && old && text.startsWith(old.text)) {
                    const suffix = text.slice(old.text.length);
                    const tail = node.lastChild;
                    if (tail?.nodeType === Node.TEXT_NODE) tail.appendData(suffix);
                    else node.append(suffix);
                    old.text = text;
                    old.pending = null;
                } else {
                    node.textContent = text;
                    state.lines[i] = {text,tokens:[]};
                }
            }
            while (content.children.length > lines.length) {
                content.lastElementChild.remove();
                content.lastChild?.remove(); // newline
            }
            if (!changed) return;
            state.lines.length = lines.length;
            state.lang = lang;
            state.first = first;
            state.live = live;
            state.revision++;
            state.dirty = !/^(text|txt|plain|plaintext|mermaid|mmd|log|console)$/.test(lang)
                && (lang.length > 0 || !live || lines.join('\n').length >= 64);
            schedule(code,state);
        }

        const controls = code => name => code.querySelector('[data-code-action="'+name+'"]');
        function refresh(code, fromPatch = false) {
            const d = code.dataset;
            let state = states.get(code);
            if (!state) {
                state = {page:0, expanded:false, lines:[], revision:0, lastJob:-Infinity};
                states.set(code,state);
                observe(code,state);
            }
            if (fromPatch) {
                const input = [d.source,d.lang,d.fold,d.preview,d.unfinished,d.en,d.streaming];
                if (state.input && input.every((value,i) => state.input[i] === value)) return;
                state.input = input;
            }
            const get = controls(code);
            const en = d.en === 'true';
            const labels = en ?
                {quote:'Quote in reply',copy:'Copy code',more:'Code options',wrap:'Wrap lines',numbers:'Line numbers',
                larger:'Larger text',smaller:'Smaller text',reset:'Reset font size',prev:'Previous',next:'Next',preview:'Preview'} :
                {quote:'引用代码到草稿',copy:'复制代码',more:'代码选项',wrap:'自动换行',numbers:'显示行号',
                larger:'增大字号',smaller:'减小字号',reset:'恢复默认字号',prev:'上一页',next:'下一页',preview:'预览'};
            if (state.en !== en) {
                for (const [name,label] of Object.entries(labels)) {
                    const button = get(name);
                    if (!button) continue;
                    button.setAttribute('aria-label',label);
                    if (button.matches('.rc-actions > button')) button.setAttribute('data-tooltip','');
                    else button.title = label;
                }
                state.en = en;
            }
            const pages = d.pages.split(',');
            const foldable = d.fold === 'true';
            // A previously unfolded live fence may acquire a fold button
            // when the turn finishes. Keep already visible lines in place.
            if (foldable && !state.foldable && state.lines.length > 24) state.expanded = true;
            state.foldable = foldable;
            if (foldable && !state.expanded) state.page=0;
            state.page = Math.min(state.page, pages.length-1);
            const [start, first] = pages[state.page].split(':').map(Number);
            const end = state.page+1 < pages.length ? Number(pages[state.page+1].split(':')[0]) : d.source.length;
            const visible = d.source.slice(start,end).replace(/(?:\r\n|[\r\n\u2028\u2029])$/,'');
            const lines = visible.split(/\r\n|[\r\n\u2028\u2029]/);
            if (foldable && !state.expanded) lines.length = Math.min(24,lines.length);
            const body = code.firstElementChild;
            body.classList.toggle('numbered',get('numbers').ariaChecked === 'true');
            body.classList.toggle('wrap',get('wrap').ariaChecked === 'true');
            body.style.setProperty('--rc-gutter', 'calc('+Math.max(2,String(first+lines.length-1).length)+'ch + 1.5em)');
            const content = body.querySelector('code');
            content.setAttribute('aria-label',d.lang || (en?'Code':'代码'));
            renderLines(code,state,lines,first,d.lang.toLowerCase(),d.streaming === 'true');

            const info = body.querySelector('.rc-info');
            info.hidden = !d.preview && d.unfinished !== 'true';
            get('preview').hidden = !d.preview;
            get('preview').textContent = labels.preview;
            info.querySelector('span').textContent = d.unfinished === 'true'
                ? (en?'Missing closing fence':'代码围栏未闭合') : d.lang.toUpperCase();
            const paging = pages.length > 1 && (!foldable || state.expanded);
            body.querySelector('.rc-foot').hidden = !foldable && !paging;
            get('fold').hidden = !foldable;
            get('fold').textContent = state.expanded ? (en?'Collapse':'收起代码') : (en?'Show all code':'展开全部代码');
            body.querySelector('.rc-pages').hidden = !paging;
            body.querySelector('.rc-pages span').textContent = (state.page+1)+' / '+pages.length;
            get('prev').disabled = state.page === 0;
            get('next').disabled = state.page+1 === pages.length;
            get('reset').textContent = state.size ? (en?'Reset · ':'重置 · ')+state.size : (en?'Default size':'默认字号');
            get('reset').disabled = !state.size;
            get('larger').disabled = state.size >= 23;
            get('smaller').disabled = state.size <= 11;
        }

        let openMenu;
        function hide(focus=false) {
            if (!openMenu) return;
            openMenu.hidden = true;
            const button = openMenu.previousElementSibling;
            button.setAttribute('aria-expanded','false');
            if (focus) button.focus({preventScroll:true});
            openMenu = null;
        }
        document.addEventListener('pointerdown', event => {
            if (openMenu && !openMenu.parentElement.contains(event.target)) hide();
        },true);
        document.addEventListener('focusin', event => {
            if (openMenu && !openMenu.parentElement.contains(event.target)) hide();
        });
        document.addEventListener('keydown', event => {
            if (event.key==='Escape' && openMenu) {hide(true); event.preventDefault();event.stopPropagation()}
        },true);
        document.addEventListener('click', event => {
            const button = event.target.closest('[data-code-action]');
            if (!button || button.disabled) return;
            const code = button.closest('.reader-code');
            const state = states.get(code);
            if (!state) return;
            const body = code.firstElementChild;
            const action = button.dataset.codeAction;
            if (action === 'copy' || action === 'quote' || action === 'preview') {
                if (!event.isTrusted) return;
                hide();
                const kind = action === 'preview' ? code.dataset.preview : action;
                if (kind) post(kind,button,code.dataset.source,code.dataset.lang);
                if (action === 'copy') {
                    button.classList.add('rc-copied');
                    clearTimeout(state.copyTimer);
                    state.copyTimer = setTimeout(()=>button.classList.remove('rc-copied'),1400);
                }
                return;
            }
            if (action === 'more') {
                const menu = button.nextElementSibling;
                const wasOpen = openMenu === menu;
                hide();
                if (!wasOpen) {
                    openMenu = menu;
                    menu.hidden = false;
                    button.setAttribute('aria-expanded','true');
                    const box = button.getBoundingClientRect();
                    menu.classList.toggle('above',box.bottom+menu.offsetHeight+12>innerHeight && box.top>menu.offsetHeight+8);
                }
                return;
            }
            if (action === 'wrap' || action === 'numbers') {
                button.ariaChecked = button.ariaChecked === 'true' ? 'false' : 'true';
            } else if (action === 'fold') {
                state.expanded = !state.expanded;
                state.page = 0;
            } else if (action === 'prev' || action === 'next') {
                state.page += action === 'prev' ? -1 : 1;
                body.querySelector('pre').scrollLeft = 0;
            } else if (action === 'reset') {
                state.size = undefined;
                body.style.removeProperty('--rc-size');
            } else if (action === 'larger' || action === 'smaller') {
                const current = state.size || Math.round(parseFloat(getComputedStyle(body.querySelector('code')).fontSize));
                state.size = Math.min(23,Math.max(11,current+(action==='larger'?2:-2)));
                body.style.setProperty('--rc-size',state.size+'px');
            }
            refresh(code);
        });
        afterPatch(root => {
            if (openMenu && !openMenu.isConnected) hide();
            if (root.matches?.('.reader-code')) refresh(root,true);
            for (const code of root.querySelectorAll('.reader-code')) refresh(code,true);
        });
    })();
    """#
}
