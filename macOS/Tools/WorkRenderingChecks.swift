import AppKit
import Foundation
import SwiftUI
import WebKit

@main @MainActor enum WorkRenderingChecks {
    static func wheel() async throws {
        let frame=CGRect(x:50,y:80,width:650,height:360)
        let window=NSWindow(contentRect:frame,styleMask:.borderless,backing:.buffered,defer:false)
        window.alphaValue=0
        window.isReleasedWhenClosed=false
        let host=NSHostingView(rootView:ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing:0) {
                    Color.clear.frame(height:900)
                    WorkPreview(html:"<math><mi>x</mi></math>",measured:{ _ in }).frame(height:320)
                    Color.clear.frame(height:1).id("end")
                }
            }.modifier(WorkScrollFollow(proxy:proxy,target:"end",revision:0,en:true))
        }.frame(width:frame.width,height:frame.height))
        window.contentView=host
        window.orderBack(nil)
        defer {window.close()}
        func surface(_ v:NSView)->WorkPreview.Surface? {
            if let web=v as? WorkPreview.Surface {return web}
            for child in v.subviews {if let web=surface(child) {return web}}
            return nil
        }
        try await Task.sleep(for:.milliseconds(900))
        host.layoutSubtreeIfNeeded()
        guard let web=surface(host),web.embedded,let scroll=web.enclosingScrollView else{preconditionFailure("missing transcript scroll parent")}
        let before=scroll.contentView.bounds.origin.y
        let wheel=CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:1,wheel1:105,wheel2:0,wheel3:0)!
        let pt=window.convertPoint(toScreen:web.convert(NSPoint(x:100,y:150),to:nil))
        wheel.location=CGPoint(x:pt.x,y:(NSScreen.screens.first?.frame.maxY ?? 0)-pt.y)
        wheel.setIntegerValueField(.mouseEventWindowUnderMousePointer,value:Int64(window.windowNumber))
        let event=NSEvent(cgEvent:wheel)!
        web.scrollWheel(with:event)
        try await Task.sleep(for:.milliseconds(200))
        let after=scroll.contentView.bounds.origin.y
        print("WHEEL",before,after)
        precondition(abs(before-after)>1)
        print("PASS vertical wheel over embedded math scrolls parent transcript")
    }
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        let aliases = "````html\n<p>x</p>\n```\n````\n\n~~~htm\n<b>y</b>\n~~~"
        let mathText = #"""
        **误差分析** · 行内 $a_i^2+b_i^2=c_i^2$ 和 \(\sqrt{x}\)。

        \[
        \sum_{i=1}^{n} \frac{x_i}{n}
        \]

        $$\int_0^1 t^2\,dt=\frac{1}{3}$$

        ~~~sh
        echo "$HOME" "$PWD"
        ~~~
        """#
        let math = WorkMarkdown(mathText)
        let segments = math.blocks.flatMap { b -> [InlineMath.Segment] in
            guard case .prose(let value,_) = b.content else{return []}
            return InlineMath.parts(value)
        }
        precondition(segments.filter{$0.display != nil}.count==4)
        let formulas=await MathTypesetter.shared.html(segments)
        precondition(formulas?.contains("<mfrac>")==true && formulas?.contains("<msqrt>")==true)
        let unsafeFormula = await MathTypesetter.shared.html([.init(text:#"$\href{javascript:alert(1)}{abc}$"#,display:false)])
        precondition(unsafeFormula?.contains("<a ")==false)
        print("PASS inline, display, escaped delimiters and offline math")
        let callout = WorkMarkdown("> [!NOTE]\n> Main text")
        precondition(callout.blocks.first?.nest.callout == .note)
        let snippets = WorkMarkdown(aliases).blocks.compactMap { b -> WorkMarkdown.Snippet? in
            if case .snippet(let s) = b.content { return s }
            return nil
        }
        precondition(snippets.count == 2 && snippets.allSatisfy(\.html))
        precondition(snippets[0].code.contains("```") && snippets[0].code.contains("<p>x</p>"))
        let symbols = WorkMarkdown("1. Main\n   - [ ] Case one\n   - [x] Case two\n2. End")
        precondition(symbols.blocks.count == 4)
        precondition(symbols.blocks.map(\.nest.depth) == [1, 2, 2, 1])
        precondition(
            symbols.blocks.compactMap(\.nest.marker) == [
                .ordinal(1), .task(false), .task(true), .ordinal(2),
            ])
        let table = WorkMarkdown("| a | b | c |\n|:--|--:|:--:|\n| **X** | | `Y` |\n")
        if case .table(let value) = table.blocks[0].content {
            precondition(value.rows.count == 2 && value.rows[1][1].characters.isEmpty)
            precondition(value.alignments == [.left, .right, .center])
            precondition(value.rows[1][0].inlinePresentationIntent?.contains(.stronglyEmphasized) == true)
        } else {
            preconditionFailure("table")
        }
        for src in [
            "<html><body>test</body></html>", "<div>Raw</div>", "<span>Inline</span>",
            "<div>Many\n\nParagraphs</div>",
        ] {
            if case .snippet(let snippet) = WorkMarkdown(src).blocks[0].content {
                precondition(snippet.html)
            } else {
                preconditionFailure("html")
            }
        }
        let finalDocument = "<!doctype html>\n<html>\n<title>展示结果</title>\n\n<body><p>完成</p></body></html>"
        let artifact = WorkMarkdown("完整结果如下。\n\n" + finalDocument)
        precondition(artifact.blocks.count == 2 && artifact.previewID == 1)
        if case .snippet(let content) = artifact.blocks[1].content {
            precondition(content.code == finalDocument && content.supportsPreview)
        } else {
            preconditionFailure("Raw HTML lost document structure")
        }
        precondition(WorkMarkdown(aliases).previewID == nil)
        precondition(WorkMarkdown("~~~\n" + finalDocument + "\n~~~").previewID == 0)
        precondition(WorkMarkdown("~~~text\n" + finalDocument + "\n~~~").previewID == nil)
        precondition(WorkMarkdown("~~~html\n<p>完成</p>\n~~~\n\n后文").previewID == nil)
        let partial = WorkMarkdown("~~~~html\n<div>半成品</div>\n~~~")
        if case .snippet(let snippet) = partial.blocks[0].content {
            precondition(!snippet.closed && !snippet.supportsPreview && partial.previewID == nil)
        } else {
            preconditionFailure("Incomplete fences must stay on source")
        }
        let progress = """
            项目仓库为 example/City-Atlas。

            ### 一、已经完成的工作

            | 发生日期 | 工作 | 实际进展 | 来源 |
            |---|---|---|---|
            | 12 月 13 日 | 地图整理 | 整理街道、建筑、公园、历史照片和采访五类资料，共 73 个地点入口，补齐版本索引与指南。 | GitHub #d7a3412 |
            | 12 月 13 日 | 样本复核 | S1–S17 全量检查完成，两份交接手册已提交。 | GitHub #1b38b96 |
            | 12 月 13 日 | 验收平台统一 | 正式验收统一使用新站点，保留历史资料复现入口。 | GitHub #84e5a31 |
            | 12 月 14 日 | 首版调整 | 恢复 80 个采样点，另开分支继续开发。 | GitHub #7f33ec5 |
            | 12 月 14 日 | 性能实验 | C6、C7 跨区域复现完成，本轮决定继续采用原有指标。 | 关联任务 |
            | 12 月 16 日 | 回放修复 | 修复工具参数排序造成的回放差异，回归测试通过。 | GitHub #a967bc1 |
            | 12 月 16 日 | 表格归档 | 发布 A/B/C 配对样本清单，完成报告交付。 | GitHub、Orca |

            其中，**73 个地点入口**已通过目录整理核查。每个地点的现场核验仍在进行中。
            """
        let report = WorkMarkdown(progress)
        precondition(report.blocks.count == 4)
        guard case .prose(let heading, 3) = report.blocks[1].content,
            case .table(let grid) = report.blocks[2].content,
            case .prose(let last, 0) = report.blocks[3].content
        else { preconditionFailure("markdown report") }
        precondition(String(heading.characters) == "一、已经完成的工作")
        precondition(grid.rows.count == 8 && grid.rows.allSatisfy { $0.count == 4 })
        precondition(String(grid.rows[1][2].characters).hasSuffix("补齐版本索引与指南。"))
        precondition(String(grid.rows[7][3].characters) == "GitHub、Orca")
        precondition(String(last.characters).hasSuffix("现场核验仍在进行中。"))
        let cli = WorkSession()
        let answer = WorkLine(mine: false, text: progress)
        cli.lines = [WorkLine(mine: true, text: progress), answer]
        cli.output = ["› " + progress, "→  turn.completed", progress, "✓  exit 0"]
        precondition(cli.consoleReplies.count == 1 && cli.consoleReplies[2]?.id == answer.id)
        cli.output.removeFirst()
        precondition(cli.consoleReplies[1]?.id == answer.id)
        cli.output = ["› " + progress, "✓  exit 0"]
        precondition(cli.consoleReplies.isEmpty)
        print("PASS Chinese progress table, console log isolation, incomplete fences and final HTML")
        let chapters = WorkMarkdown("## 结论\n\n~~~sh\n# ignore this comment\n~~~\n\n> ### 引用\n\n## 计划")
        precondition(BriefingArticle(document: chapters, english: false).sections.map(\.count) == [0, 3, 1])
        let tight = WorkMarkdown("### 汇总\n\n|日期|正文|\n|---|---|\n|今天|已完成<br>已复核|\n")
        if case .table(let grid) = tight.blocks.last?.content {
            precondition(String(grid.rows[1][1].characters) == "已完成\n已复核")
        } else {
            preconditionFailure("Compact Chinese table")
        }
        let unsafe =
            "[a](javascript:alert(1)) [b](file:///tmp/unreadable) [c](https://user:password@example.org/) ![d](https://example.org/file.png) [e](https://example.org/)"
        if case .prose(let text, _) = WorkMarkdown(unsafe).blocks[0].content {
            precondition(text.runs.compactMap(\.link).map(\.absoluteString) == ["https://example.org/"])
            precondition(text.runs.allSatisfy { $0.imageURL == nil })
        } else {
            preconditionFailure("links")
        }
        let sample = #"let number = "星光" // demo"#
        let colored = WorkCodeColors.colorize(sample, language: "swift")
        precondition(String(colored.characters) == sample && colored.runs.count > 3)
        let long = String(repeating: "A", count: WorkMarkdown.maximumBytes + 1)
        if case .literal(let text) = WorkMarkdown(long).blocks[0].content {
            precondition(text == long)
        } else {
            preconditionFailure("oversized")
        }
        print(
            "PASS markup, nesting, lists, table alignment and blank cells, links, raw HTML, code colors and long reply."
        )

        let out = URL(fileURLWithPath: CommandLine.arguments[1])
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let window = NSWindow(
            contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let sheet = #"""
            ## 城市观察 · 第三周

            **本轮结论**　把旧站点的 `24 条` 记录一起核对，详见 [进度说明](https://example.org/)。

            > [!TIP]
            > 环湖段的温度曲线更平稳，可以留作下一轮的对照。

            | 地点 | 状态 | 记录数 | 备注 |
            |:--|:---:|--:|:--|
            | 南岸码头 | **完成** | 36 | 已核查 |
            | 植物园 | 复测 | 18 | 校准 `A7` |
            | 湖边栈道 | 排期中 | 6 | 补采傍晚时段 |

            ### 下一步
            1. 整理参照样本
               - [x] 统一三处站点的时间
               - [ ] 核对仪器的校准日期
            2. 准备观测摘要

            ```swift
            struct Reading {
                let station: String
                let count = 36  // valid observations
            }
            ```

            ```html
            <section><h2>南岸码头</h2><p>36 条有效观测</p></section>
            ```
            """#
        let stress = #"""
            # Heading
            - [ ] First
              - Nested words **bold** plus _italics_ and ~~deleted~~
              - This list item spans a second line in a very narrow view, without spilling outside its host.
            - [x] Last

            | Language | Value | State | Updated | Reviewer | Area |
            |---|---:|:--|---|---|---|
            | Swift | 12 | **OK** | Last month | Ada | Weather |
            | HTML | | Good | This week | Kay | Outdoors |

            ---

            ~~~python
            for station in locations:
                print(station, "verified", 1200, 2200, 360, 9999, 1895, 1765, 138, 362, 374, 126, 125, 88888)
            ~~~
            """#
        let app = JarvisStore(
            dataFolder: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("fixtures/desktop"))
        let library = MemoryStore(folder: app.home.deletingLastPathComponent().appendingPathComponent("memory"))
        let row = MemoryRecord(title: "城市图册", body: progress, category: .projects)
        precondition(library.save(row))
        let fixture = """
            这里是本周的汇总。

            ~~~html
            <!DOCTYPE html>
            <html lang="zh">
            <head><meta charset="utf-8"><title>City summary</title>
            <style>body{color:#233253;background:#f8faff;padding:6px 12px}
            h2{font-size:21px}small{color:#336a62}th{background:#e7edf9}td{background:white}
            strong{color:#135fbe}</style></head>
            <body><h2>城市图册 · 第三周</h2><small>实地走访和资料核验</small>
            <p>本周完成 <strong>36</strong> 处站点复核，计划新增 4 个采样点。</p>
            <table><tr><th>地点</th><th>状态</th><th>备注</th></tr>
            <tr><td>南岸码头</td><td>已核查</td><td>已提交现场记录</td></tr>
            <tr><td>植物园</td><td>复测</td><td>增加温度测量点</td></tr></table></body></html>
            ~~~
            """
        let samples: [(String, AnyView, Int, Bool)] = [
            ("diagram",AnyView(ChatDiagram(source:"flowchart LR\nA[输入]-->B[校验]\nB-->C[完成]",en:false).frame(height:270)),625,true),
            ("math",AnyView(WorkReply(source:mathText,english:false).frame(minHeight:315)),625,true),
            ("day", AnyView(WorkBubble(row: WorkLine(mine: false, text: sheet), agent: .codex)), 746, false),
            ("night", AnyView(WorkBubble(row: WorkLine(mine: false, text: sheet), agent: .antigravity)), 625, true),
            ("narrow", AnyView(WorkBubble(row: WorkLine(mine: false, text: stress), agent: .claude)), 444, false),
            ("home", AnyView(ChatEntryView(item: Entry(user: false, text: progress))), 746, false),
            ("home-small", AnyView(ChatEntryView(item: Entry(user: false, text: progress))), 465, true),
            ("console", AnyView(WorkConsoleReply(source: progress, english: false)), 746, false),
            (
                "report",
                AnyView(
                    BriefingReader(page: BriefingPage(body: progress), title: "复盘", kind: .review)
                        .frame(height: 730)), 762, false
            ),
            ("memory", AnyView(MemoryDetail(initial: row, preview: false)), 628, false),
            ("home-html", AnyView(ChatEntryView(item: Entry(user: false, text: fixture))), 720, false),
        ]
        func web(in view: NSView) -> WKWebView? {
            if let surface = view as? WKWebView { return surface }
            for child in view.subviews {
                if let surface = web(in: child) { return surface }
            }
            return nil
        }
        try await wheel()
        for (name, body, width, dark) in samples {
            app.english = name == "narrow"
            let root = body.environmentObject(app).environmentObject(library)
            let skin: NSAppearance.Name = dark ? .darkAqua : .aqua
            window.appearance = NSAppearance(named: skin)
            let view = NSHostingView(
                rootView: root.padding(20).frame(width: CGFloat(width)).fixedSize(
                    horizontal: false, vertical: true
                )
                .background(dark ? Color(nsColor: .windowBackgroundColor) : .white)
                .environment(\.locale, Locale(identifier: name == "narrow" ? "en_US" : "zh_CN"))
                .environment(\.colorScheme, dark ? .dark : .light).environment(
                    \.controlActiveState, .active))
            window.contentView = view
            for _ in 0..<3 {
                view.layoutSubtreeIfNeeded()
                let size = view.fittingSize
                window.setContentSize(size)
                view.frame = NSRect(origin: .zero, size: size)
                try await Task.sleep(for: .milliseconds(170))
            }
            if name=="diagram" {
                guard let surface=web(in:view) else{preconditionFailure("diagram missing")}
                for _ in 0..<70 {
                    if (try? await surface.evaluateJavaScript("document.querySelectorAll('svg text').length") as? Int) ?? 0 > 0 {break}
                    try await Task.sleep(for:.milliseconds(60))
                }
                let shot=try await surface.takeSnapshot(configuration:nil)
                let image=NSBitmapImageRep(data:shot.tiffRepresentation!)!
                try image.representation(using:.png,properties:[:])!.write(to:out.appendingPathComponent("diagram-surface.png"))
                let drawn=try await surface.evaluateJavaScript("document.querySelector('svg')?.textContent.includes('输入') ?? false")
                precondition(drawn as? Bool == true)
            }
            if name=="math" {
                guard let surface=web(in:view) else{preconditionFailure("Math WebKit missing")}
                for _ in 0..<50 {
                    if (try? await surface.evaluateJavaScript("document.querySelectorAll('math').length") as? Int) ?? 0 > 0 {break}
                    try await Task.sleep(for:.milliseconds(100))
                }
                let count=try await surface.evaluateJavaScript("document.querySelectorAll('math').length")
                precondition(count as? Int ?? 0 > 0)
                let shot = try await surface.takeSnapshot(configuration:nil)
                let bitmap=NSBitmapImageRep(data:shot.tiffRepresentation!)!
                let bytes=bitmap.representation(using:.png,properties:[:])!
                precondition(bytes.count>1200)
                try bytes.write(to:out.appendingPathComponent("math-surface.png"))
            }
            if name == "home-html" {
                for _ in 0..<80 where web(in: view)?.title != "City summary" {
                    try await Task.sleep(for: .milliseconds(100))
                }
                precondition(web(in: view)?.title == "City summary")
            }
            // Guard against a return to the inline-only chat path, which collapses
            // rows to tightly stacked plain-text lines and a raw delimiter.
            if name == "home" { precondition(view.bounds.height > 455) }
            if name == "home-small" { precondition(view.bounds.height > 625) }
            print("Layout", name, view.bounds.size)
            precondition(
                view.bounds.width == CGFloat(width) && view.bounds.height > 190 && view.bounds.height < 1600
            )
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: Int(view.bounds.height),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0)!
            window.effectiveAppearance.performAsCurrentDrawingAppearance {
                view.cacheDisplay(in: view.bounds, to: rep)
            }
            let png = rep.representation(using: .png, properties: [:])!
            precondition(png.count > 5000)
            try png.write(to: out.appendingPathComponent(name + ".png"))
        }

        print("PASS \(samples.count) native layouts including Home, console, briefs, memory detail and Home HTML")
        // A local loopback observer captures unexpected resource requests. No account or session is used.
        guard let port = Int(ProcessInfo.processInfo.environment["PROBE_PORT"] ?? "") else {
            preconditionFailure("Run Tools/check-work-rendering.sh")
        }
        let url = "http://127.0.0.1:\(port)/test"
        let context = WorkPreview.Guard()
        let cfg = WorkPreview.Guard.configuration()
        precondition(
            !cfg.websiteDataStore.isPersistent && !cfg.defaultWebpagePreferences.allowsContentJavaScript)
        let surface = WorkPreview.Surface(
            frame: NSRect(x: 0, y: 0, width: 600, height: 360), configuration: cfg)
        window.setContentSize(surface.bounds.size)
        window.contentView = surface
        let probe = """
            <title>Local</title>
            <script>document.title='Fail'; fetch('\(url)')</script>
            <img src="\(url)"><link rel="stylesheet" href="\(url)"><iframe src="\(url)"></iframe>
            <style>body{background-image:url('\(url)')}</style><p>Safety check</p>
            <meta http-equiv="refresh" content="0;url=\(url)">
            """
        context.render(probe, in: surface)
        for _ in 0..<100 where surface.title != "Local" {
            try await Task.sleep(for: .milliseconds(100))
        }
        try await Task.sleep(for: .milliseconds(800))
        print("Preview title", surface.title ?? "-", "url", surface.url?.absoluteString ?? "-")
        precondition(surface.title == "Local" && surface.url?.absoluteString == "about:blank")
        let html = """
            <title>Second</title>
            <style>
            body{margin:0;background:#f1f5f9;padding:24px;color:#213353}
            header{display:flex;align-items:center;justify-content:space-between}
            h1{font-weight:680;letter-spacing:-.5px;font-size:24px}small{color:#15766c;font-weight:bold}
            article{background:white;border-radius:18px;padding:18px 22px;margin:16px 0}
            strong{font-size:32px;color:#185fa3;display:block}
            meter{width:100%;height:16px}summary{cursor:pointer}
            </style>
            <header><h1>城市观察 · 南岸码头</h1><small>第三周</small></header>
            <article>有效观测<strong>36 / 40</strong><meter min="0" max="40" value="36">90%</meter></article>
            <details open><summary>现场记录</summary>傍晚水温稳定，周六继续补采。</details>
            """
        context.render(html, in: surface)
        for _ in 0..<70 where surface.title != "Second" {
            try await Task.sleep(for: .milliseconds(100))
        }
        precondition(surface.title == "Second")
        try await Task.sleep(for: .milliseconds(350))
        let image = try await surface.takeSnapshot(configuration: nil)
        let snap = NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!
        try snap.write(to: out.appendingPathComponent("preview.png"))
        WorkPreview.dismantleNSView(surface, coordinator: context)
        print(
            "PASS static WebKit HTML loaded, external navigation and script blocked, content refreshed.")
    }
}
