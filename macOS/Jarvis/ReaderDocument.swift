import Foundation

/// One immutable local page. Neither message text nor generated HTML is
/// interpolated into JavaScript. Only the isolated client world owns the bridge.
enum ReaderDocument {
    static let html = #"""
    <!doctype html>
    <html><head><meta charset="utf-8">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; worker-src blob:; img-src data:; style-src 'unsafe-inline'; frame-src 'none'; base-uri 'none'; form-action 'none'">
    <style>
    @font-face{font-family:system-latin;src:local("SF Pro Text"),local(".AppleSystemUIFont");unicode-range:U+0-24F,U+300-36F,U+1E00-1EFF}
    @font-face{font-family:system-cjk;src:local("PingFang SC");unicode-range:U+2E80-9FFF,U+F900-FAFF,U+FF00-FFEF}
    @font-face{font-family:miSans-latin;src:local("MiSansVF"),local("MiSans-Regular");unicode-range:U+0-24F,U+300-36F,U+1E00-1EFF}
    @font-face{font-family:vivoSans-latin;src:local("vivoSans-Regular"),local("vivoSansSCVF");unicode-range:U+0-24F,U+300-36F,U+1E00-1EFF}
    @font-face{font-family:miSans-cjk;src:local("MiSansVF"),local("MiSans-Regular");unicode-range:U+2E80-9FFF,U+F900-FAFF,U+FF00-FFEF}
    @font-face{font-family:vivoSans-cjk;src:local("vivoSans-Regular"),local("vivoSansSCVF");unicode-range:U+2E80-9FFF,U+F900-FAFF,U+FF00-FFEF}
    :root {
        --fg:#262626; --muted:#797979; --line:rgba(0,0,0,.095);
        --soft:rgba(0,0,0,.045); --surface:#fff; --accent:#0676db;
        --action-side:30px; --action-radius:8px;
        color-scheme:light; font:14px/1.5 -apple-system,BlinkMacSystemFont,sans-serif;
    }
    :root.dark {
        --fg:#e7e7e8; --muted:#a6a6aa; --line:rgba(255,255,255,.13);
        --soft:rgba(255,255,255,.065); --surface:#222327; --accent:#59acff; color-scheme:dark;
    }
    * { box-sizing:border-box }
    html,body {margin:0;height:100%;overflow:hidden;background:transparent;color:var(--fg)}
    body {overflow-wrap:anywhere}
    [hidden] {display:none!important}
    button,summary,footer,.meta,.issue,.files,#rail {user-select:none;-webkit-user-select:none}
    button,summary,[role=link],[data-action] {cursor:pointer}
    button {background:none;border:none;color:inherit;font:inherit;padding:0}
    button:disabled {cursor:default;opacity:.45}
    button:focus-visible,summary:focus-visible,[role=link]:focus-visible {outline:2px solid var(--accent);outline-offset:2px}
    svg {display:inline-block;flex:none;vertical-align:middle}
    #viewport {position:absolute;inset:0;overflow-y:auto;overflow-x:hidden;scrollbar-width:none;outline:none;overscroll-behavior:none}
    #viewport::-webkit-scrollbar {display:none}
    #feed {margin:auto;padding:14px 0 39px;width:min(732px,max(1px,100% - 92px))}
    .quote-preview #feed {width:calc(100% - 40px);padding:0 0 20px}
    .quote-preview #end {display:none}
    #entries>article {display:flex;flex-direction:column;align-items:stretch;gap:7px;position:relative}
    #entries>article+article {margin-top:22px}
    #entries>article[data-match] {outline:1px solid #f59e0b;outline-offset:3px;border-radius:12px;background:#f59e0b14}
    #entries>article.user {align-items:flex-end;width:fit-content;max-width:100%;margin-left:auto}
    .bubble {max-width:min(580px,100%);padding:11px 16px;border-radius:17px;background:rgba(0,0,0,.058)}
    .dark .bubble {background:rgba(255,255,255,.075)}
    .message-plain,.quoted>div {white-space:pre-wrap;overflow-wrap:anywhere;cursor:text}
    .quoted {padding-bottom:5px}
    .quoted>summary {font-size:12px;color:var(--muted)}
    .quoted>.markdown {margin-top:6px}
    .quoted>div {border-left:3px solid var(--line);padding-left:9px;margin-top:6px;color:var(--muted)}
    .foldable,.message-plain {max-height:7.5em;overflow:hidden}
    [data-expanded] :is(.foldable,.message-plain),[data-match] :is(.foldable,.message-plain) {max-height:none;overflow:visible}
    .fold {align-self:flex-start;font-size:12px;color:var(--muted)}
    .fold:hover {color:var(--fg)}
    article>footer,.issue,.meta {display:flex;gap:6px;align-items:center;color:var(--muted);font-size:11px}
    /* Keep SVGs on the same pixel grid when the row appears. Fading the entire
       footer can temporarily move it to a separate WebKit compositing layer. */
    article>footer {font-size:10.5px;min-height:var(--action-side)}
    /* Live output and agent rows have no footer. Keep the latest saved message's
       actions visible, and reserve the same space on all earlier messages. */
    #entries>article:has(~ article>footer):not(:hover)>footer:not(:focus-within) {
        opacity:0;pointer-events:none
    }
    article>footer time {opacity:.74}
    button.reader-action {
        display:grid;place-items:center;flex:none;width:var(--action-side);height:var(--action-side);
        appearance:none;border-radius:var(--action-radius);color:var(--muted)
    }
    button.reader-action:enabled:is(:hover,:active,[aria-expanded=true]) {color:var(--fg)}
    button.reader-action>svg {display:block;pointer-events:none}
    .press-face {transform-box:fill-box;transform-origin:center;transition:opacity .16s ease,transform .16s ease}
    .press-face>rect {fill:var(--fg);fill-opacity:0;transition:fill-opacity .11s ease}
    button:enabled:is(:hover,[aria-expanded=true]) .press-face>rect {fill-opacity:.07}
    button:enabled:active .press-face>rect {fill-opacity:.14}
    button:enabled:active .press-face {opacity:.7}
    @media (prefers-reduced-motion:no-preference) {
        button:enabled:active .press-face {transform:scale(.92)}
    }
    .issue,.working {font-size:13px}
    .issue button,.chip {color:var(--accent)}
    /* Match the native loader's three overlapping strokes, 90 ms apart. */
    .kubai-loader-stroke {animation:kubai-pulse 720ms ease-in-out infinite}
    @keyframes kubai-pulse {0%,100%{opacity:1}18.75%,81.25%{opacity:.25}}
    .files,.chip,.chip :is([data-action=file],[data-action=attachment]),.md-image,.ra-image {display:flex;align-items:center;gap:6px}
    .files {overflow:auto;padding:2px 0}
    .chip {background:var(--soft);border-radius:10px;flex:none;gap:2px;padding:2px;font-size:12px}
    .sent-files {flex-wrap:wrap;justify-content:flex-end}
    .chip :is([data-action=file],[data-action=attachment]) {padding:3px 6px;border-radius:6px;transition:background-color .11s ease,opacity .16s ease,scale .16s ease}
    .chip :is([data-action=file],[data-action=attachment]):hover {color:var(--fg);background:var(--soft)}
    .chip :is([data-action=file],[data-action=attachment]):enabled:active {opacity:.7;scale:.92}
    .chip span {max-width:240px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
    .md-image,.ra-image {flex-wrap:wrap;max-width:100%;text-align:left}
    .reader-thumb {display:block;max-width:min(100%,560px);max-height:360px;border-radius:12px;object-fit:contain}
    button.reader-thumb {font-size:12px;color:var(--muted);padding:5px 9px;background:var(--soft)}
    #older {display:block;margin:0 auto 18px;color:var(--muted);font-size:12px}
    #older:hover {color:var(--fg)}
    #end {position:fixed;left:50%;bottom:34px;transform:translateX(-50%);z-index:5;border-radius:50%;color:var(--fg)}
    #end .press-face {
        display:grid;place-items:center;width:100%;height:100%;pointer-events:none;border-radius:inherit;
        background:color-mix(in srgb,var(--surface) 84%,transparent);
        border:1px solid color-mix(in srgb,var(--muted) 38%,transparent)
    }
    #end:hover .press-face {background:color-mix(in srgb,var(--surface) 78%,var(--fg) 6%)}
    #rail {position:fixed;inset:0 0 0 auto;width:12px;z-index:8;touch-action:none;opacity:0;transition:opacity .15s}
    #rail:hover,#rail.show,#rail:active {opacity:1;cursor:grab}
    #rail:active {cursor:grabbing}
    #thumb {position:absolute;top:0;right:3px;width:4px;border-radius:10px;background:var(--muted);opacity:.52}
    #rail:hover #thumb,#rail:active #thumb {width:7px;opacity:.85}
    #reader-tip {
        position:fixed;z-index:20;pointer-events:none;-webkit-user-select:none;user-select:none;
        background:#000;color:#fff;border-radius:10px;padding:6px 10px;
        font-size:12px;font-weight:500;line-height:18px;width:max-content;max-width:calc(100% - 12px)
    }
    @media(prefers-reduced-motion:reduce){*{animation:none!important;transition:none!important}}
    \#(ReaderMarkdown.css)
    \#(ReaderCode.css)
    \#(ReaderActivity.css)
    </style></head>
    <body>\#(ReaderIcon.definitions)<div id="viewport" tabindex="0"><main id="feed">
    <button id="older" hidden></button><div id="entries"></div></main></div>
    <button id="end" class="reader-action" hidden><span class="press-face">\#(ReaderHTML.icon(.arrowDown))</span></button>
    <div id="rail" hidden><div id="thumb"></div></div>
    <div id="reader-tip" hidden aria-hidden="true"></div>
    </body></html>
    """#

    static let script = #"""
    (() => {
    'use strict';
    const viewport = document.getElementById('viewport'), entries = document.getElementById('entries'),
          older = document.getElementById('older'), end = document.getElementById('end'),
          rail = document.getElementById('rail'), thumb = document.getElementById('thumb');
    const hooks = [], afterPatch = fn => hooks.push(fn);
    let session = '', en = false, following = true, requesting = false, moving = 0;
    let lastEdge, fade, grab, lastJump, highlight;
    const post = (action, element, value = '', language = '') => {
        const id = element?.closest('article[data-id]')?.dataset.id || '';
        window.webkit.messageHandlers.reader.postMessage({session,id,action,value:String(value),language});
    };
    \#(ReaderMarkdown.js)
    \#(ReaderCode.js)
    \#(ReaderActivity.js)

    // Match DeskTooltip's delay and spacing. Keep the single hint outside
    // the scrollable transcript so it cannot move or enter a text selection.
    const tip = document.getElementById('reader-tip');
    let tipTarget, tipTimer;
    function hideTip() {
        clearTimeout(tipTimer);
        tipTarget = null;
        tip.hidden = true;
    }
    function scheduleTip(event) {
        const button = event.target.closest('button[data-tooltip]');
        if (!button || button.disabled || button === tipTarget || event.buttons) return;
        if (event.type === 'focusin' && !button.matches(':focus-visible')) return;
        hideTip();
        tipTarget = button;
        tipTimer = setTimeout(() => {
            if (!button.isConnected || document.querySelector('.rc-menu:not([hidden])')) return hideTip();
            const box = button.getBoundingClientRect();
            if (!box.width || box.bottom <= 0 || box.top >= innerHeight) return hideTip();
            tip.textContent = button.getAttribute('aria-label');
            tip.hidden = false;
            const x = box.left + (box.width - tip.offsetWidth) / 2;
            // Reserve the lower edge covered by the native composer.
            const y = box.bottom + 6 + tip.offsetHeight <= innerHeight - 31
                ? box.bottom + 6 : box.top - 6 - tip.offsetHeight;
            tip.style.left = Math.round(Math.max(6, Math.min(x,innerWidth-tip.offsetWidth-6)))+'px';
            tip.style.top = Math.round(Math.max(6,y))+'px';
        },650);
    }
    document.addEventListener('pointerover',scheduleTip);
    document.addEventListener('focusin',scheduleTip);
    document.addEventListener('pointerout',event=>{
        if (tipTarget?.contains(event.target) && !tipTarget.contains(event.relatedTarget)) hideTip();
    });
    for (const type of ['focusout','pointerdown','pointercancel','click','keydown','scroll'])
        document.addEventListener(type,hideTip,true);
    window.addEventListener('blur',hideTip);
    window.addEventListener('resize',hideTip);

    function folds(row) {
        const box = row.querySelector('.bubble>.message-plain, :scope>.foldable');
        const button = row.querySelector(':scope>.fold, .bubble>.fold');
        if (!button || !box) return;
        const expanded = row.hasAttribute('data-expanded');
        button.hidden = row.hasAttribute('data-match') || (!expanded && box.scrollHeight <= box.clientHeight + 1);
        button.textContent = expanded ? (en ? 'Collapse':'收起') : (en ? 'Expand':'展开');
        button.setAttribute('aria-expanded', String(expanded));
    }

    // Match blocks within their own parent. Stable text nodes, open details,
    // horizontally scrolled tables, focused controls and code panels survive.
    function patch(old, next) {
        if (old.nodeType === 3) {
            if (old.data !== next.data) {
                if (next.data.startsWith(old.data)) old.appendData(next.data.slice(old.length));
                else old.replaceData(0,old.length,next.data);
            }
            return;
        }
        if (old.nodeType !== 1) return;
        for (const attr of old.getAttributeNames()) {
            if (!next.hasAttribute(attr) && !['open','data-page'].includes(attr)) old.removeAttribute(attr);
        }
        for (const {name,value} of next.attributes) {
            if ((name === 'open' && old.tagName === 'DETAILS') || name === 'data-page') continue;
            if (old.getAttribute(name) !== value) old.setAttribute(name,value);
        }
        if (old.dataset.managed !== 'true') reconcile(old,next);
    }
    function reconcile(parent, template) {
        let current = parent.firstChild;
        const retained = Number(template.dataset?.retained);
        if (retained > 0) current = parent.children[retained] || null;
        // A decoded image is owned by the thumbnail loader, not by Markdown.
        if (current?.classList?.contains('reader-thumb') && pendingImages.get(parent)===parent.dataset.value)
            current = current.nextSibling;
        for (const fresh of Array.from(template.childNodes)) {
            const key = fresh.dataset?.key;
            if (current && key && current.dataset?.key !== key) {
                const found = Array.from(parent.children).find(el => el.dataset.key === key);
                if (found) current = parent.insertBefore(found,current);
            }
            if (!current || current.nodeName !== fresh.nodeName || current.dataset?.key !== key) {
                parent.insertBefore(fresh,current);
            } else {
                if (!current.isEqualNode(fresh)) patch(current,fresh);
                current = current.nextSibling;
            }
        }
        while (current) { const next = current.nextSibling; current.remove(); current = next; }
    }

    const maxScroll = () => Math.max(0,viewport.scrollHeight - viewport.clientHeight);
    const atEnd = () => maxScroll() - viewport.scrollTop <= 1;
    function metrics() {
        const extent = maxScroll(), height = viewport.clientHeight, done = atEnd();
        rail.hidden = extent <= 1;
        const size = Math.min(height,Math.max(26,height*height/(height+extent)));
        thumb.style.height = size+'px';
        thumb.style.transform = 'translateY('+(extent ? viewport.scrollTop*(height-size)/extent : 0)+'px)';
        end.hidden = done || !!moving;
        if (done !== lastEdge) { lastEdge=done; post('edge',null,done ? '1':'0'); }
        if (!older.hidden && viewport.scrollHeight<=height+2) earlier();
    }
    function earlier() {
        if (requesting || older.hidden) return;
        requesting = true;
        post('earlier',null);
    }
    older.onclick = earlier;
    function cancel() { if (moving) cancelAnimationFrame(moving); moving = 0; }
    function jumpToEnd(animated) {
        cancel();
        following = true;
        const start = viewport.scrollTop, time = performance.now();
        // WebKit suspends animation frames in hidden readers.
        if (!animated || document.hidden || matchMedia('(prefers-reduced-motion: reduce)').matches) {
            viewport.scrollTop = maxScroll(); metrics(); return;
        }
        function frame(now) {
            const t = Math.min(1,(now-time)/280), eased = (1 - Math.cos(Math.PI*t))/2;
            viewport.scrollTop = start + (maxScroll()-start)*eased;
            moving = t<1 ? requestAnimationFrame(frame) : 0;
            metrics();
        }
        moving = requestAnimationFrame(frame);
    }
    end.onclick = () => jumpToEnd(true);
    document.addEventListener('visibilitychange', () => {
        if (document.hidden && moving) jumpToEnd(false);
    });
    viewport.addEventListener('wheel',cancel,{passive:true});
    viewport.addEventListener('scroll',() => {
        if (!moving) following = atEnd();
        if (!following && viewport.scrollTop < 140 && !older.hidden && !moving) earlier();
        rail.classList.add('show'); clearTimeout(fade);
        fade=setTimeout(()=>rail.classList.remove('show'),950);
        metrics();
    },{passive:true});
    function seek(event) {
        if (grab == null) return;
        viewport.scrollTop = maxScroll()*(event.clientY-grab)/Math.max(1,viewport.clientHeight-thumb.offsetHeight);
        following = atEnd();
    }
    rail.onpointerdown = event => {
        if (event.button !== 0) return;
        event.preventDefault(); cancel(); rail.setPointerCapture(event.pointerId);
        grab = event.target===thumb ? event.clientY-thumb.getBoundingClientRect().top : thumb.offsetHeight/2;
        seek(event);
    };
    rail.onpointermove = seek;
    rail.onlostpointercapture = () => {grab = null};

    function anchor() {
        // Capture the first visible message before inserting history above it.
        const row = Array.from(entries.children).find(row=>row.getBoundingClientRect().bottom>0);
        return row && {node:row,y:row.getBoundingClientRect().top};
    }
    function restore(mark) {
        if (moving) return;
        if (mark?.node.isConnected) viewport.scrollTop += mark.node.getBoundingClientRect().top-mark.y;
        else if (following && getSelection().isCollapsed) viewport.scrollTop = maxScroll();
    }
    document.addEventListener('click',event=>{
        if (event.target.closest('summary,.fold,.md-pager,.rc-foot')) following = false;
        const retry = event.target.closest('button.reader-thumb');
        if (retry && event.isTrusted) {
            const parent = retry.parentElement;
            retry.remove();
            post('thumbnail',parent,parent.dataset.value);
            return;
        }
        const el = event.target.closest('[data-action],.fold');
        if (!el || !event.isTrusted) return;
        if (el.classList.contains('fold')) {
            const row = el.closest('article');
            row.toggleAttribute('data-expanded');
            folds(row); metrics(); return;
        }
        post(el.dataset.action,el,el.dataset.value);
    });
    document.addEventListener('keydown', event=>{
        if (event.key !== 'Enter' || !event.isTrusted) return;
        const el = event.target.closest('a[data-action]');
        if (el) {event.preventDefault();post(el.dataset.action,el,el.dataset.value);}
    });
    const images = new IntersectionObserver(observations=>{
        for (const {isIntersecting,target} of observations) if (isIntersecting) {
            images.unobserve(target);
            post('thumbnail',target,target.dataset.value);
        }
    },{root:viewport,rootMargin:'180px'});
    const pendingImages = new WeakMap();
    function enhance(row) {
        for (const fn of hooks) fn(row);
        for (const target of row.querySelectorAll('.md-image,.ra-image[data-action=generated]')) {
            if (pendingImages.get(target) !== target.dataset.value) {
                pendingImages.set(target,target.dataset.value); images.observe(target);
            }
        }
        folds(row);
    }
    function thumbnail(turn,key,data) {
        const row=Array.from(entries.children).find(el=>el.dataset.turn===turn);
        if (!row) return;
        for (const el of row.querySelectorAll('.md-image,.ra-image')) {
            if (el.dataset.value!==key || el.querySelector('.reader-thumb')) continue;
            if (!data) {
                const retry=document.createElement('button');
                retry.className='reader-thumb';
                retry.textContent=en ? 'Preview unavailable · Retry' : '预览不可用 · 重新加载';
                el.prepend(retry);
                continue;
            }
            const img=document.createElement('img');
            img.className='reader-thumb'; img.alt='';
            img.onload=()=>{
                if (!el.isConnected || el.dataset.value!==key || el.querySelector('.reader-thumb')) return;
                const above = !following && el.getBoundingClientRect().bottom < 0;
                const before = above ? el.getBoundingClientRect().bottom : 0;
                el.prepend(img);
                if (above) viewport.scrollTop += el.getBoundingClientRect().bottom-before;
            };
            img.src=data;
        }
    }

    let lastWidth = 0;
    new ResizeObserver(()=>{
        if (lastWidth !== viewport.clientWidth) {
            lastWidth=viewport.clientWidth;
            for (const row of entries.children) folds(row);
        }
        restore(); metrics();
        if (!moving && atEnd()) following = true;
    }).observe(document.getElementById('feed'));
    new ResizeObserver(()=>{restore();metrics()}).observe(viewport);
    function apply(payload) {
        const reset = session !== payload.session;
        if (reset || payload.styleChanged) hideTip();
        if (reset) {
            session=payload.session;
            cancel(); getSelection().removeAllRanges(); entries.replaceChildren();
            following=!payload.quotePreview; lastEdge=undefined; lastJump=null; highlight=null; requesting=false;
            if (payload.quotePreview) viewport.scrollTop=0;
        }
        const mark = !reset && !following && payload.prepend ? anchor() : null;
        en = payload.en;
        document.documentElement.lang = en ? 'en' : 'zh-CN';
        document.documentElement.classList.toggle('dark',payload.dark);
        document.documentElement.classList.toggle('quote-preview',payload.quotePreview);
        document.documentElement.style.fontSize = payload.points+'px';
        document.documentElement.style.fontFamily = payload.family;
        end.title = en ? 'Back to bottom' : '回到底部';
        end.setAttribute('aria-label',end.title);
        if (older.dataset.offset!==String(payload.offset) || payload.styleChanged) {
            older.dataset.offset=payload.offset;
            older.hidden=!payload.offset;
            older.textContent=en ? 'Load earlier messages ('+payload.offset+')' : '加载更早的消息（'+payload.offset+'）';
            requesting=false;
        }
        const rows = new Map(Array.from(entries.children,row=>[row.dataset.turn,row]));
        const changed = [];
        let current=entries.firstElementChild;
        for (const [turn,id,user] of payload.order) {
            let row=rows.get(turn);
            if (!row) {row=document.createElement('article');row.dataset.turn=turn;}
            if (current!==row) entries.insertBefore(row,current);
            current=row.nextElementSibling;
            const saved = row.dataset.id==='live' && id!=='live';
            if (row.dataset.id!==id) row.dataset.id=id;
            row.classList.toggle('user',user);
            if (!row.hasAttribute('aria-label') || payload.styleChanged)
                row.setAttribute('aria-label',user ? (en ? 'You':'我') : 'MemoraX Work');
            if (Object.hasOwn(payload.html,turn)) {
                const tpl=document.createElement('template');
                tpl.innerHTML=payload.html[turn];
                reconcile(row,tpl.content);
                const box = saved && row.querySelector(':scope>.foldable');
                if (box && box.scrollHeight>box.clientHeight+1) row.dataset.expanded='';
                changed.push(row);
            }
            rows.delete(turn);
        }
        for (const row of rows.values()) row.remove();
        if (tipTarget && !tipTarget.isConnected) hideTip();
        for (const row of changed) enhance(row);
        if (payload.styleChanged) for (const row of entries.children) folds(row);
        if (highlight?.dataset.id!==payload.highlight) {
            if (highlight) { highlight.removeAttribute('data-match'); folds(highlight); }
            highlight=Array.from(entries.children).find(row=>row.dataset.id===payload.highlight);
            if (highlight) { highlight.dataset.match=''; folds(highlight); }
        }
        if (payload.jump && payload.jump!==lastJump && highlight) {
            lastJump=payload.jump; cancel(); following=false;
            const bounds=highlight.getBoundingClientRect();
            viewport.scrollTop+=bounds.top+bounds.height*payload.y-viewport.clientHeight/2;
        } else if (payload.bottom) jumpToEnd(false);
        else restore(mark);
        metrics();
        return true;
    }
    globalThis.transcript={apply,thumbnail};
    })()
    """#
}
