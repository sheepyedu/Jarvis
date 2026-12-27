import SwiftUI
import JavaScriptCore

/// Mask math before CommonMark consumes TeX escapes, underscores or matrix
/// separators. The original characters remain available to copy and search.
private enum MathSpan: AttributedStringKey {
    typealias Value = Bool
    static let name = "local.jarvis.math.display"
}

struct InlineMath {
    private static let expression = try! NSRegularExpression(pattern:
        #"(?ms)^[ \t]{0,3}(\x60{3,}|~{3,})[^\n]*\n.*?(?:^[ \t]{0,3}\1[ \t]*$|\z)|(\x60+)[^\n]*?\2|\\\$|(\$\$(?:\\.|(?!\$\$).)+?\$\$|\\\[.+?\\\]|\\\(.+?\\\)|(?<!\$)\$(?![\s$])(?:\\[^\n]|[^$\\\n])+?(?<!\s)\$(?![\d$]))"#)
    let masked: String
    private var slots = [Character:(String,Bool)]()
    init(_ source:String) {
        guard source.contains("$") || source.contains("\\(") || source.contains("\\["),
              !source.unicodeScalars.contains(where:{ (0xE000...0xF8FF).contains($0.value) })
        else { masked=source;return }
        var out = "", tail = source.startIndex
        for match in Self.expression.matches(in:source,range:NSRange(source.startIndex...,in:source)) {
            guard let span = Range(match.range(at:3),in:source), slots.count < 6400 else {continue}
            let raw=String(source[span])
            let block=raw.hasPrefix("$$") || raw.hasPrefix("\\[")
            let token=Character(UnicodeScalar(0xE000+slots.count)!)
            slots[token]=(raw,block)
            out += source[tail..<span.lowerBound]
            out.append(token)
            tail=span.upperBound
        }
        masked = out + source[tail...]
    }
    func restore(_ body:inout AttributedString) {
        guard !slots.isEmpty else {return}
        var result=AttributedString()
        var start=body.startIndex
        for i in body.characters.indices {
            guard let (raw,block)=slots[body.characters[i]] else {continue}
            result.append(body[start..<i])
            var part=AttributedString(raw)
            part[MathSpan.self]=block
            result.append(part)
            start=body.characters.index(after:i)
        }
        result.append(body[start...])
        body=result
    }
    static func contains(_ value:AttributedString)->Bool {
        value.runs.contains { $0[MathSpan.self] != nil }
    }
    struct Segment:Sendable {
        let text:String
        let display:Bool?
    }
    static func parts(_ body:AttributedString)->[Segment] {
        body.runs.map { run in
            let raw=String(body[run.range].characters)
            if let display=run[MathSpan.self] {return Segment(text:raw,display:display)}
            var html=escape(raw)
            if run.inlinePresentationIntent?.contains(.stronglyEmphasized)==true {html="<b>"+html+"</b>"}
            if run.inlinePresentationIntent?.contains(.emphasized)==true {html="<i>"+html+"</i>"}
            if run.backgroundColor != nil {html="<code>"+html+"</code>"}
            if let url=run.link,WorkMarkdown.permitted(url) {html="<a href=\""+escape(url.absoluteString)+"\">"+html+"</a>"}
            return Segment(text:html,display:nil)
        }
    }
    static func escape(_ text:String)->String {
        text.replacingOccurrences(of:"&",with:"&amp;").replacingOccurrences(of:"<",with:"&lt;")
            .replacingOccurrences(of:">",with:"&gt;").replacingOccurrences(of:"\"",with:"&quot;")
    }
}

/// KaTeX runs off the main thread, offline. Only the bundled library is
/// evaluated. The model's TeX is a string argument, never script or HTML.
actor MathTypesetter {
    static let shared=MathTypesetter()
    private lazy var render:JSValue? = {
        let url=Bundle.main.url(forResource:"katex.min",withExtension:"js",subdirectory:"Math")
        guard let url, let source=try? String(contentsOf:url,encoding:.utf8),let vm=JSContext() else {return nil}
        vm.evaluateScript(source)
        return vm.evaluateScript("""
        (function(tex,display){ return katex.renderToString(tex,{
          displayMode:display,output:'mathml',trust:false,throwOnError:true,maxExpand:500,maxSize:20
        }) })
        """)
    }()
    func html(_ runs:[InlineMath.Segment])->String? {
        guard let render else {return nil}
        var result=""
        for run in runs {
            if Task.isCancelled {return nil}
            guard let display=run.display else {result += run.text; continue}
            let length = run.text.hasPrefix("$$") || run.text.hasPrefix("\\") ? 2 : 1
            let tex=String(run.text.dropFirst(length).dropLast(length))
            if tex.utf8.count <= 16384, let value=render.call(withArguments:[tex,display]),value.isString,
               let formula=value.toString() {
                result += display ? "<div class='equation'>"+formula+"</div>" : formula
            } else {
                render.context.exception = nil
                result += InlineMath.escape(run.text)
            }
        }
        return result
    }
}

struct FormulaParagraph: View {
    let value:AttributedString
    let size:Int
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openURL) private var openURL
    @State private var width=0
    @State private var height:CGFloat=28
    @State private var bodyHTML:String?
    var body: some View {
        Group {
            if let bodyHTML {
                let html="""
                <style>html,body{background:transparent;margin:0;padding:0;overflow:hidden}
                body{font:\(size)px/1.6 system-ui;white-space:pre-wrap;color:\(scheme == .dark ? "#F4EEDF":"#1D3657");width:\(width)px;overflow-x:auto}
                a{color:\(scheme == .dark ? "#95C3DA":"#295B79")}math{font-size:1.1em}.equation{overflow-x:auto;padding:6px 0}</style>
                """ + bodyHTML
                WorkPreview(html:html,measured:{ height=max(20,$0) },open:{openURL($0)})
                    .frame(height:height)
            } else { Text(value).textSelection(.enabled) }
        }
        .frame(maxWidth:.infinity,alignment:.leading)
        .onGeometryChange(for:Int.self){Int($0.size.width.rounded(.down))} action:{width=max(1,$0)}
        .task(id:value) {
            let markup=await MathTypesetter.shared.html(InlineMath.parts(value))
            if !Task.isCancelled {bodyHTML=markup}
        }
    }
}
