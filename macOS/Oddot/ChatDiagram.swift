import SwiftUI

/// The trusted, bundled Orca renderer runs in an isolated WebKit world. Only
/// a sanitized SVG is inserted into the static, network-disabled document.
struct ChatDiagram:View {
    let source:String
    let en:Bool
    var large=false
    @Environment(\.colorScheme) private var scheme
    var body:some View {
        let dark=scheme == .dark
        let html="""
        <style>
        :root{color-scheme:\(dark ? "dark":"light");--pele-bg:\(dark ? "#25262b":"#fafafa");
          --pele-fg:\(dark ? "#ebedf4":"#232735");--pele-line:\(dark ? "#a7b4d2":"#61698b");
          --pele-surface:\(dark ? "#343846":"#e6eaf8");--pele-border:\(dark ? "#6d7a99":"#98a4c2");
          --pele-accent:#788dff;--pele-muted:\(dark ? "#b4bed4":"#566482")}
        body{margin:0;min-height:100vh;display:grid;place-items:center;background:var(--pele-bg);color:var(--pele-fg)}
        svg{box-sizing:border-box;padding:14px;width:\(large ? "auto":"100%");max-height:\(large ? "none":"98vh");height:auto}
        </style>
        <p>\(en ? "If no diagram appears, check the Mermaid source." : "未显示图表时，请切换至源码检查 Mermaid 语法。")</p>
        """
        WorkPreview(html:html,diagram:source)
    }
}
