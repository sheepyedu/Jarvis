// Pinned to Orca's xterm stack. Search options adapted from stablyai/orca
// terminal-pane/search/terminal-search-options.ts (see Orca-LICENSE.txt).
(() => {
  const send = data => window.webkit.messageHandlers.pty.postMessage(data);
  const link = (e, url) => { e.preventDefault(); if (e.isTrusted) send({url}); };
  const term = new Terminal({fontFamily:'Menlo, monospace',fontSize:13,scrollback:8000,
    cursorBlink:true,allowProposedApi:true,allowTransparency:false,disableStdin:false,
    linkHandler:{activate:link},
    theme:{background:'#15161a',foreground:'#e1e2e6',cursor:'#adc7ff',selectionBackground:'#314466'}});
  const fit = new FitAddon.FitAddon(), search = new SearchAddon.SearchAddon();
  term.loadAddon(fit);
  term.loadAddon(search);
  term.loadAddon(new WebLinksAddon.WebLinksAddon(link));
  term.loadAddon(new Unicode11Addon.Unicode11Addon());
  term.unicode.activeVersion = '11';
  const surface = document.getElementById('console');
  term.open(surface);
  term.onResize(({cols,rows}) => send({cols,rows}));
  term.onData(input=>send({input}));
  term.attachCustomKeyEventHandler(e=>{
    if (!e.metaKey || e.isComposing) return true;
    if (['+','-','=','0','a'].includes(e.key)) {
      e.preventDefault();
      if (e.type==='keydown') {
        if (e.key==='a') term.selectAll();
        else { term.options.fontSize=e.key==='0'?13:Math.max(9,Math.min(28,term.options.fontSize+(e.key==='-'?-1:1)));fit.fit(); }
      }
      return false;
    }
    return !['c','v','f'].includes(e.key);
  });
  search.onDidChangeResults(({resultIndex,resultCount})=>send({resultIndex,resultCount}));
  const decorations={matchBackground:'#5c4a00',matchBorder:'#5c4a00',matchOverviewRuler:'#ffcc00',
    activeMatchBackground:'#c4580e',activeMatchBorder:'#ffcf6b',activeMatchColorOverviewRuler:'#ff9900'};
  window.findInTerminal=(query,back,incremental,caseSensitive,regex)=>{
    try {
      if (!query) { search.clearDecorations();term.clearSelection();send({resultIndex:-1,resultCount:0});return false; }
      if (regex) new RegExp(query);
      return search[back?'findPrevious':'findNext'](query,{incremental,caseSensitive,regex,decorations});
    } catch {search.clearDecorations();send({resultIndex:-1,resultCount:-1});return false;}
  };
  let next;
  new ResizeObserver(()=>{cancelAnimationFrame(next);next=requestAnimationFrame(()=>fit.fit())}).observe(surface);
  window.renderChunk = data => new Promise(done=>term.write(Uint8Array.from(atob(data),c=>c.charCodeAt(0)),()=>done(true)));
  window.activeTerminal = () => {fit.fit();term.focus()};
  window.activeTerminal();
  send({ready:true,cols:term.cols,rows:term.rows});
})();
