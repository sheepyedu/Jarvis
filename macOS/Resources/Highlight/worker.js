// This worker processes one displayed page at a time. It has no DOM or native bridge.
const aliases = new Map([
    ['python2','python'], ['python3','python'], ['shell','bash'], ['htm','xml'], ['text/html','xml'],
    ['sqlite','sql'], ['postgres','sql'], ['postgresql','sql'], ['mysql','sql'], ['vue','xml']
]);
const candidates = ['javascript','python','swift','json','xml','css','bash','sql','java','cpp','go','rust'];

// Translate Highlight.js's escaped markup to UTF-16 ranges. Never send HTML to
// the renderer. Carry nested scopes across newlines (e.g. multiline comments).
function ranges(html, source) {
    const lines = [[]], scopes = [];
    let from = 0, column = 0, start = 0, count = 0;
    const tags = /<span class="([\w -]+)">|<\/span>|\n|&(?:amp|lt|gt|quot|#x27);/g;
    function flush() {
        const scope = scopes.at(-1);
        if (column > start && scope && scope !== 'hljs-punctuation' && scope !== 'hljs-operator') {
            lines.at(-1).push(start, column, scope);
            count++;
        }
        start = column;
    }
    for (const match of html.matchAll(tags)) {
        column += match.index - from;
        from = match.index + match[0].length;
        if (match[0][0] === '&') { column++; continue; }
        flush();
        if (match[1]) scopes.push(match[1]);
        else if (match[0] === '\n') {
            if (column !== source[lines.length - 1]?.length) return null;
            lines.push([]);
            start = column = 0;
        } else scopes.pop();
        // Avoid producing thousands of DOM nodes for a dense minified line.
        if (count > 2048) return null;
    }
    column += html.length - from;
    flush();
    return lines.length === source.length && column === source.at(-1).length ? lines : null;
}

self.onmessage = ({data: {lines, lang, detected}}) => {
    let tokens = null;
    try {
        const text = lines.join('\n');
        let language = aliases.get(lang) || lang;
        if (!language) {
            if (detected == null) {
                const result = hljs.highlightAuto(text.slice(0, 1024), candidates);
                detected = result.relevance >= 2 ? result.language : '';
            }
            language = detected;
        }
        if (language && hljs.getLanguage(language)) {
            const result = hljs.highlight(text, {language, ignoreIllegals: true});
            tokens = ranges(result.value, lines);
        }
    } catch {
        // An unsupported or incomplete program stays readable and selectable.
    }
    self.postMessage({tokens, detected});
};
