import Foundation

/// Only the same public summaries and filtered step details as ChatActivityView
/// enter the reader. Native actions resolve images and team members by ID.
enum ReaderActivity {
    static func render(_ value: ChatActivity, en: Bool, writing: Bool, voice: Bool, reply: String?) -> String {
        let steps = ChatActivityView.displayed(value, reply: reply)
        let groups = ChatActivityView.segments(steps)
        let key = "activity-\(value.id)"
        func group(_ steps: [ChatActivity.Step], compact: Bool) -> String {
            let summary = ActivitySummary(value: value, en: en, writing: writing,
                                          steps: steps, compact: compact, voice: voice)
            let part = summary.primary ? "primary" : steps.first.map { "step-\($0.id)" } ?? "status"
            return disclosure(summary, key: "\(key)-\(part)")
        }
        var result = ""
        for segment in groups {
            if segment.progress, let step = segment.steps.first {
                let html = step.id.hasPrefix("image:") ? image(step, en: en) : markdown(step, en: en)
                result += #"<div data-key="\#(escape(key + "-update-" + step.id))">\#(html)</div>"#
            } else {
                result += group(segment.steps, compact: true)
            }
        }
        if groups.isEmpty {
            if value.steps.isEmpty || !steps.isEmpty { result = group(steps, compact: false) }
        } else if value.ended == nil && groups.last?.progress == true {
            result += group([], compact: false)
        }
        return result.isEmpty ? "" : #"<div class="reader-activity" data-key="\#(key)">\#(result)</div>"#
    }

    private static func escape(_ string: String) -> String { ReaderHTML.escape(string) }

    private static func markdown(_ step: ChatActivity.Step, en: Bool) -> String {
        let live = step.state == .running
        let source = live ? StreamingMarkdown.display(step.text) : step.text
        let html = ReaderMarkdown.render(WorkMarkdown(source).blocks, en: en, streaming: live)
        return #"<div class="markdown">\#(html)</div>"#
    }

    private static func image(_ step: ChatActivity.Step, en: Bool) -> String {
        let label: String
        if step.state == .failed {
            label = en ? "Image generation failed" : "图片生成失败"
        } else if step.generatedImage != nil {
            return #"<button type="button" class="ra-image" data-action="generated" data-value="\#(escape(step.id))">\#(icon(.photo))\#(en ? "View image" : "查看生成的图片")</button>"#
        } else if step.state == .running {
            label = en ? "Generating image…" : "正在生成图片…"
        } else {
            label = en ? "No local image returned" : "客户端未返回本地图片"
        }
        return #"<div class="ra-status">\#(icon(.photo))\#(label)</div>"#
    }

    private static func disclosure(_ group: ActivitySummary, key: String) -> String {
        let activity = group.value
        let en = group.en
        let glyph: Icon = group.running ? .spark : (group.compact ? .terminal : .clock)
        var info = ""
        if group.running {
            info = #"<time data-start="\#(activity.started.timeIntervalSince1970)" lang="\#(en ? "en" : "zh")"></time>"#
        } else if !group.compact, let end = activity.ended {
            info = "<time>\(escape(group.seconds(end)))</time>"
        }
        if !group.compact, !activity.steps.isEmpty {
            info += "<span>· \(activity.steps.count) \(en ? "steps" : "步")</span>"
        }
        var rows = group.steps.map { row($0, group: group) }.joined()
        if let retries = activity.retries {
            rows += "<div>\(en ? "Automatic retries: \(retries)" : "自动重试 \(retries) 次")</div>"
        }
        if let first = activity.firstTextAt {
            let seconds = escape(group.seconds(first))
            rows += "<div>\(en ? "First text after " + seconds : seconds + "后开始返回正文")</div>"
        }
        if group.steps.isEmpty {
            let prompt: String
            if group.running && !group.writing {
                prompt = en ? "Waiting for a public update from the provider…" : "正在等待客户端返回进展…"
            } else {
                prompt = en ? "The provider returned no public summary for this turn." : "本轮客户端未返回公开摘要。"
            }
            rows += "<div>\(prompt)</div>"
        }
        // Keep waiting hints visible even when the activity is collapsed.
        var note = ""
        if group.running && !group.writing {
            if activity.retry != nil {
                note = #"<div class="ra-note">\#(en ? "The client will retry. No need to resend." : "客户端会自动重试，无需重复发送。")</div>"#
            } else {
                let signal = (activity.lastSignal ?? activity.started).timeIntervalSince1970
                note = #"<div class="ra-note" data-signal="\#(signal)" lang="\#(en ? "en" : "zh")" hidden></div>"#
            }
        }
        let label = escape(group.title)
        return """
        <div data-key="\(escape(key))">
        <details class="ra-group" data-key="\(escape(key))-details">
          <summary>\(icon(glyph))<span>\(label)</span>\(info)\(icon(.chevron))</summary>
          <div class="ra-timeline" role="region" aria-label="\(label)" tabindex="0">\(rows)</div>
        </details>\(note)
        </div>
        """
    }

    private static func row(_ step: ChatActivity.Step, group: ActivitySummary) -> String {
        let glyph: String
        var state = ""
        switch step.kind {
        case .tool:
            glyph = indicator(step.state)
            state = "<small>\(escape(step.state.title(group.en)))</small>"
        case .summary: glyph = icon(.spark)
        case .plan: glyph = icon(.list)
        case .update: glyph = icon(.message)
        }
        let detail = step.detail.map { Self.detail(group.detail($0, for: step), en: group.en, id: step.id) } ?? ""
        let content = step.kind == .tool ? "" : markdown(step, en: group.en)
        return """
        <div class="ra-row" data-key="step-\(escape(step.id))">
          <div class="ra-status">\(glyph)<span>\(escape(group.label(step)))</span>\(state)</div>
          \(detail)\(content)
        </div>
        """
    }

    private static func detail(_ text: String, en: Bool, id: String) -> String {
        let preview = String(text.prefix(140)).components(separatedBy: "\n").first ?? ""
        let lines = ToolPresentation.readable(text, en: en).components(separatedBy: "\n")
        let patch = lines.contains { $0.hasPrefix("@@ ") } ||
            (lines.contains { $0.hasPrefix("+") } && lines.contains { $0.hasPrefix("-") })
        let contents = lines.map { line -> String in
            let value = escape(line)
            if patch {
                if line.hasPrefix("+") { return #"<span class="ra-add">\#(value)</span>"# }
                if line.hasPrefix("-") { return #"<span class="ra-del">\#(value)</span>"# }
                if line.hasPrefix("@@") { return #"<span class="ra-hunk">\#(value)</span>"# }
            }
            return value
        }.joined(separator: "\n")
        return """
        <details class="ra-detail" data-key="detail-\(escape(id))">
          <summary>\(icon(.chevron))<span>\(escape(preview))</span><span>\(en ? "Execution details" : "执行详情")</span></summary>
          <button type="button" data-action="copy" data-value="\(escape(text))">\(icon(.copy))\(en ? "Copy details" : "复制详情")</button>
          <pre>\(contents)</pre>
        </details>
        """
    }

    static func team(_ journal: WorkJournal, en: Bool) -> String {
        let children = journal.children
        let active = children.filter { $0.phase == .running }.count
        let count = active > 0 ? "\(active)/\(children.count) \(en ? "running" : "进行中")" : "\(children.count)"
        let tokens = journal.tokens.map { "<span>\($0.formatted()) tokens</span>" } ?? ""
        let root = escape(journal.root)
        var rows = ""
        if children.count > 5 {
            rows = #"<button type="button" data-action="team" data-value="\#(root)">\#(en ? "All \(children.count) agents" : "查看全部 \(children.count) 个智能体")</button>"#
        }
        for member in children.prefix(5) {
            let nested = member.parent == journal.root ? "" : icon(.nested)
            rows += """
            <button type="button" class="ra-member" data-action="team" data-value="\(escape(member.id))">
            \(nested)\(indicator(member.phase))<span>\(escape(member.title))</span><span>\(escape(member.note))</span>
            <span>\(escape(member.phase.title(en)))</span>\(icon(.chevron))
            </button>
            """
        }
        return """
        <div class="ra-team" data-key="team">
          <details open data-key="agents">
            <summary>\(icon(.chevron))\(icon(.users))\(en ? "Agents" : "智能体协作")<span>\(count)</span></summary>
            \(rows)
          </details>
          <div>\(tokens)<button type="button" data-action="team" data-value="\(root)">\(en ? "Activity" : "执行记录")</button></div>
        </div>
        """
    }

    private enum Icon: String {
        case terminal = "M5 4h14q2 0 2 2v12q0 2-2 2H5q-2 0-2-2V6q0-2 2-2zM7 9l3 3-3 3m6 0h4"
        case clock = "M12 3a9 9 0 1 1-9 9m0-8v5h5M12 7v5l3 2"
        case spark = "M10 4q1 7 8 8-7 1-8 8-1-7-8-8 7-1 8-8zm8-2v6m-3-3h6"
        case list = "M4 6h.1M4 12h.1M4 18h.1M9 6h11M9 12h11M9 18h11"
        case message = "M6 4h12q3 0 3 3v8q0 3-3 3H9l-5 3v-4q-1-1-1-2V7q0-3 3-3z"
        case copy = "M10 8h9q2 0 2 2v9q0 2-2 2h-9q-2 0-2-2v-9q0-2 2-2zm-6 8q-1-1-1-2V5q0-2 2-2h9q2 0 2 2"
        case photo = "M6 4h12q3 0 3 3v10q0 3-3 3H6q-3 0-3-3V7q0-3 3-3zM8 9h.1M3 16l5-4 3 3 5-5 5 5"
        case users = "M3 20v-1a4 4 0 0 1 4-4h4a4 4 0 0 1 4 4v1M5 7a4 4 0 1 0 8 0 4 4 0 1 0-8 0m12-4q5 4 0 8m1 4q3 1 3 5"
        case nested = "M5 4v8q0 3 3 3h11m-5-5 5 5-5 5"
        case chevron = "M9 6l6 6-6 6"
        case check = "M7.5 12l3 3 6-6"
        case failed = "M12 6v7m0 4v.1"
        case stopped = "M8 8h8v8H8z"
        case running = "M12 3a9 9 0 1 1-9 9"
        case unknown = "M9 9a3 3 0 1 1 4.5 2.6Q12 12.5 12 14m0 3v.1"
    }

    private static func icon(_ glyph: Icon) -> String {
        let style = glyph == .chevron ? "ra-icon ra-arrow" : "ra-icon"
        return #"<svg class="\#(style)" aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="\#(glyph.rawValue)"/></svg>"#
    }

    private static func indicator(_ phase: WorkJournal.Phase) -> String {
        let glyph: Icon
        switch phase {
        case .done: glyph = .check
        case .running: glyph = .running
        case .stopped: glyph = .stopped
        case .failed: glyph = .failed
        case .unknown: glyph = .unknown
        }
        return #"<span class="ra-indicator ra-\#(phase.rawValue)">\#(icon(glyph))</span>"#
    }

    static let css = """
    .reader-activity{display:flex;flex-direction:column;gap:12px;min-width:0}
    .ra-group,.ra-team,.ra-image,.ra-note{
        font-size:12px;line-height:1.5;color:var(--muted);font-variant-numeric:tabular-nums
    }
    .ra-group summary,.ra-team summary{
        display:flex;align-items:center;gap:7px;list-style:none;cursor:pointer;
        -webkit-user-select:none;user-select:none;font-weight:500
    }
    .ra-group summary::-webkit-details-marker,.ra-team summary::-webkit-details-marker{display:none}
    .ra-group summary:hover,.ra-team summary:hover{color:var(--fg)}
    .ra-group>summary{padding:4px 0;width:fit-content}
    .ra-group time{font-size:11px;opacity:.82}
    .ra-icon{display:inline-block;width:14px;height:14px;flex:none;vertical-align:middle}
    .ra-arrow{width:11px;height:11px;transition:transform .14s ease-out}
    details[open]>summary>.ra-arrow{transform:rotate(90deg)}
    .ra-timeline{
        box-sizing:border-box;max-height:260px;margin-top:5px;padding:8px 14px 11px;
        border-radius:13px;overflow:auto;scrollbar-width:thin;scrollbar-color:var(--line) transparent;
        background:color-mix(in srgb,var(--fg) 3.5%,transparent);overflow-wrap:anywhere
    }
    .ra-timeline::-webkit-scrollbar{width:7px;height:7px}
    .ra-timeline::-webkit-scrollbar-track{background:transparent}
    .ra-timeline::-webkit-scrollbar-thumb{background:var(--line);background-clip:padding-box;border:2px solid transparent;border-radius:5px}
    .ra-timeline>div+div{margin-top:7px}
    .ra-status,.ra-image,.ra-detail>button,.ra-team button,.ra-team>div{
        display:flex;align-items:center;gap:7px
    }
    .ra-status>span:not(.ra-indicator){font-weight:500;color:var(--fg)}
    .ra-status small{font-size:11px}
    .ra-indicator{
        display:inline-flex;align-items:center;justify-content:center;flex:none;
        width:12px;height:12px;margin-inline:1px;color:var(--muted);border-radius:50%;box-shadow:inset 0 0 0 1.2px
    }
    .ra-indicator>.ra-icon{width:100%;height:100%;stroke-width:2.5}
    .ra-done{background:#34c759;color:white;box-shadow:none}
    .ra-failed{color:#f08a26}
    .ra-running{color:var(--accent);box-shadow:none;animation:ra-spin 1.5s linear infinite}
    @keyframes ra-spin{to{transform:rotate(360deg)}}
    @media(prefers-reduced-motion:reduce){.ra-running{animation:none}.ra-arrow{transition:none}}
    .ra-row>.markdown,.ra-detail{margin:5px 0 0 20px}
    .ra-detail summary,.ra-detail pre{font:11px/1.6 ui-monospace,Menlo,monospace}
    .ra-detail summary{gap:3px}
    .ra-detail summary span{overflow:hidden;white-space:nowrap;text-overflow:ellipsis}
    .ra-detail[open] summary span:first-of-type,.ra-detail:not([open]) summary span:last-of-type{display:none}
    .ra-detail>button,.ra-team button,.ra-image{
        color:inherit;font:inherit;background:none;border:0;padding:0;cursor:pointer
    }
    .ra-detail>button{margin:4px 0 4px auto;font-size:11px}
    .ra-detail>button:hover,.ra-team button:hover,.ra-image:hover{color:var(--fg)}
    .ra-detail pre{
        margin:0;padding:9px;white-space:pre-wrap;overflow-wrap:anywhere;cursor:text;
        background:color-mix(in srgb,var(--fg) 4%,transparent);border-radius:8px;color:var(--fg)
    }
    .ra-add{color:#148041}.ra-del{color:#cc3932}.ra-hunk{color:var(--muted)}
    :root.dark .ra-add{color:#53d381}:root.dark .ra-del{color:#ff8585}
    .ra-team{position:relative;border-radius:15px;padding:12px;background:var(--soft);border:1px solid var(--line)}
    .ra-team>div{position:absolute;top:12px;right:12px;gap:10px}
    .ra-team summary{color:var(--fg);font-weight:600;padding-right:65px}
    .ra-team summary span{color:var(--muted);font-weight:400}
    .ra-team details button{margin-top:7px}
    .ra-member{width:100%;min-height:24px;text-align:left;white-space:nowrap}
    .ra-member span:not(.ra-indicator){overflow:hidden;text-overflow:ellipsis}
    .ra-member .ra-indicator+span{color:var(--fg);max-width:145px;font-weight:500}
    .ra-member span:nth-last-child(3){flex:1}
    @media(max-width:480px){.ra-team>div span{display:none}}
    """

    static let js = """
    {
      // No native update is necessary merely to advance a running duration.
      let timer;
      const refreshActivity = root => {
        const clocks = root.querySelectorAll('.ra-group time[data-start]');
        if (!clocks.length) return;
        const now = Date.now()/1000;
        for (const clock of clocks) {
          const t = Math.max(0,Math.floor(now-Number(clock.dataset.start))), en = clock.lang === 'en';
          const minutes = t >= 60 ? Math.floor(t/60)+(en?'m ':' 分 ') : '';
          clock.textContent = t ? minutes+(t%60)+(en?'s':' 秒') : en ? '<1s' : '不到 1 秒';
        }
        for (const note of root.querySelectorAll('.ra-note[data-signal]')) {
          const t = Math.floor(now-Number(note.dataset.signal));
          note.hidden = t < 20;
          if (t >= 20) note.textContent = note.lang === 'en'
            ? 'No new progress for '+t+'s. Waiting for the client.'
            : '已有 '+t+' 秒没有新进展，正在等待客户端响应。';
        }
        if (timer == null) timer = setTimeout(() => {
          timer = null;
          refreshActivity(document);
        },1000);
      };
      afterPatch(refreshActivity);
    }
    """
}
