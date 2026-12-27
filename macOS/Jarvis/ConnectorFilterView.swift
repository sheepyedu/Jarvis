import AppKit
import SwiftUI

/// This view is the only UI for hook testing. The existing filter owns its own
/// persistent authorization, independent of the process-local switches below.
@MainActor final class HookTestSession: ObservableObject {
    static let shared = HookTestSession()
    @Published var showTests = false
    @Published private(set) var points = Set<JarvisHookPoint>()

    func enable(_ group: [JarvisHookPoint], _ on: Bool) {
        let selected = on ? points.union(group) : points.subtracting(group)
        guard selected != points else { return }
        let memoryChanged = selected.contains(.memoryChanged) != points.contains(.memoryChanged)
        JarvisHookRegistry.shared.setTesting(selected)
        if memoryChanged { HookMemoryObservation.shared.setEnabled(selected.contains(.memoryChanged)) }
        points = selected
    }

    func stop() { enable(Array(points), false) }
}

struct ConnectorHookView: View {
    @EnvironmentObject private var app: JarvisStore
    @ObservedObject private var session = HookTestSession.shared

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                Picker("Hook", selection: $session.showTests) {
                    Text(app.t("隐私过滤", "Privacy filter")).tag(false)
                    Text(app.t("Hook 测试", "Hook tests")).tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .accessibilityIdentifier("connectors.hook.tabs")
                Spacer(minLength: 2)
                if !session.points.isEmpty {
                    Button { session.stop() } label: {
                        Label(app.t("停止测试", "Stop tests"), systemImage: "stop.circle")
                    }
                    .buttonStyle(QuietPill(compact: true))
                    .help(app.t("停止所有 Hook 测试，保留隐私过滤设置", "Stop all tests and keep privacy filter settings"))
                    .accessibilityIdentifier("connectors.hook.stop")
                }
            }
            .frame(maxWidth: 900)
            if session.showTests {
                HookTestView(session: session)
            } else {
                ConnectorFilterView()
            }
        }
    }
}

private struct HookTestView: View {
    @EnvironmentObject private var app: JarvisStore
    @ObservedObject var session: HookTestSession
    @State private var counts = [JarvisHookPoint: JarvisHookRegistry.Counts]()
    @State private var checking = false
    @State private var result: String?
    @State private var blocked = false
    private let registry = JarvisHookRegistry.shared

    private func section<Content: View>(@ViewBuilder _ body: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14, content: body)
            .padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(.background.opacity(0.68), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(.quaternary))
    }

    private func row(_ points: [JarvisHookPoint], _ symbol: String, _ name: String, _ hint: String) -> some View {
        let active = session.points.isSuperset(of: points)
        let hits = points.reduce(0) { $0 + (counts[$1]?.hits ?? 0) }
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.title3).foregroundStyle(active ? Color.accentColor : Color.secondary)
                .frame(width: 32, height: 32)
                .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.headline)
                Text(hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 2)
            if active || hits > 0 {
                Text(app.t("\(hits) 次", hits == 1 ? "1 hit" : "\(hits) hits")).font(.callout).monospacedDigit()
                    .foregroundStyle(.secondary).fixedSize().padding(.top, 2)
            }
            Toggle(name, isOn: Binding(get: { active }, set: { on in
                if points.contains(.modelInput) { result = nil }
                session.enable(points, on)
            }))
            .labelsHidden().toggleStyle(.switch)
            .accessibilityIdentifier("hook." + points[0].rawValue)
        }
    }

    private func sample() {
        guard let id = registry.testID(for: .modelInput), !checking else { return }
        checking = true
        result = nil
        Task { @MainActor in
            defer { checking = false }
            let outcome: String
            do {
                let changed = try await ModelInputHooks.checkSample()
                outcome = changed ? app.t("样例已改写", "Sample modified") : app.t("样例已通过，内容保持原样", "Sample passed unchanged")
                blocked = false
            } catch {
                outcome = app.t("样例被拒绝或处理超时", "Sample rejected or timed out")
                blocked = true
            }
            if registry.testID(for: .modelInput) == id {
                result = outcome
                counts = registry.counts
            }
        }
    }

    private var model: some View {
        section {
            row([.modelInput], "text.badge.checkmark", app.t("模型输入", "Model input"),
                app.t("测试模型收到的文本。已注册的处理器可以放行、改写或拒绝文本。没有处理器时原样通过。",
                      "Test outgoing text. Registered handlers can allow, replace or reject it. With no handlers, text passes unchanged."))
            if session.points.contains(.modelInput) {
                Divider()
                Text(app.t("对新回合生效。样例使用固定文字，在本机运行，不调用模型。",
                           "Applies to new turns. The sample uses fixed text locally without calling a model."))
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button(app.t("运行样例", "Run sample")) { sample() }
                        .buttonStyle(QuietPill(compact: true)).disabled(checking)
                    if checking { ProgressView().controlSize(.small) }
                    if let result {
                        Text(result).font(.callout).foregroundStyle(blocked ? Color.orange : Color.secondary)
                    }
                }
            }
        }
    }

    private var events: some View {
        section {
            row([.chatStarted, .chatFinished, .chatBeforeSend], "bubble.left.and.bubble.right", app.t("首页对话", "Home chat"),
                app.t("记录请求开始、每轮发送前和请求结束。", "Count request starts, outgoing turns and request finishes."))
            Divider()
            row([.homeToolStarted, .homeToolFinished], "wrench.and.screwdriver", app.t("首页工具", "Home tools"),
                app.t("观察首页动态工具的调用和返回。", "Observe calls and returns for dynamic Home tools."))
            Divider()
            row([.memoryChanged], "square.stack.3d.up", app.t("记忆变化", "Memory changes"),
                app.t("检测活跃的非私密记忆变化。连续更新可能合并。", "Detect changes in active, non-private memories. Rapid updates may be grouped."))
            Divider()
            row([.dreamBeforePass, .dreamAfterCommit], "moon.stars", "Dreaming",
                app.t("观察整理开始前和新批次提交成功的事件。", "Observe pass preparation and successful new batch commits."))
            Divider()
            row([.workBeforeDispatch, .workAfterResult], "laptopcomputer", "Work",
                app.t("观察任务派发前和执行结束的事件。", "Observe task dispatch and completion."))
            Divider()
            row([.connectorBeforeStore, .connectorAfterSync], "link", app.t("连接器同步", "Connector sync"),
                app.t("统计原生来源入库前和同步完成的事件。隐私过滤单独设置。", "Count native source events before storage and after sync. Privacy filtering is managed separately."))
        }
    }

    private var details: some View {
        section {
            DisclosureGroup(app.t("各 Hook 触发次数", "Counts by hook")) {
                VStack(spacing: 8) {
                    ForEach(JarvisHookPoint.allCases, id: \.self) { point in
                        let value = counts[point] ?? .init()
                        HStack {
                            Text(verbatim: point.rawValue).font(.system(.caption, design: .monospaced))
                            Spacer()
                            if value.failures > 0 {
                                Text(app.t("失败 \(value.failures)", "\(value.failures) failed")).foregroundStyle(.orange)
                            }
                            if value.dropped > 0 {
                                Text(app.t("丢弃 \(value.dropped)", "\(value.dropped) dropped")).foregroundStyle(.orange)
                            }
                            Text(String(value.hits)).monospacedDigit()
                        }
                    }
                    Button(app.t("清空计数", "Clear counts")) { registry.clearCounts(); counts = [:] }
                        .buttonStyle(QuietPill(compact: true)).frame(maxWidth: .infinity, alignment: .trailing)
                }.padding(.top, 8).font(.callout)
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Label(app.t("按需开启，退出 Jarvis 后自动关闭。测试面板只保留本次运行的计数，不保存正文。",
                            "Enable tests as needed. They turn off when you quit Jarvis. This panel keeps only counts for this session."),
                      systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                model
                events
                details
            }
            .frame(maxWidth: 900, alignment: .leading).padding(.horizontal, 2).padding(.vertical, 6)
            .frame(maxWidth: .infinity)
        }
        .task(id: session.points) {
            counts = registry.counts
            guard !session.points.isEmpty else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                let next = registry.counts
                if counts != next { counts = next }
            }
        }
        .onChange(of: session.points) { _, points in if !points.contains(.modelInput) { result = nil } }
    }
}

struct ConnectorFilterView: View {
    @EnvironmentObject private var app: JarvisStore
    @ObservedObject private var manager = ConnectorFilterManager.shared
    @State private var port = ""
    @State private var reveal = false
    @State private var rotating = false
    @State private var testing = false
    @State private var report: FilterSelfTestResult?
    @State private var copied = ""
    @State private var rechecked: UUID?

    private var address: String { "127.0.0.1:\(manager.config.port)" }
    private var validPort: Int? {
        guard let value = Int(port), String(value) == port, (1024...65535).contains(value) else { return nil }
        return value
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                service
                if manager.storageError {
                    Label(app.t("无法安全读取或保存过滤设置。请检查文件权限。", "Cannot securely read or save filter settings. Check file permissions."),
                          systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    Button(app.t("重新读取", "Reload")) { manager.reload() }
                }
                pairing
                scope
                metrics
                documentation
                actions
            }
            .frame(maxWidth: 900, alignment: .leading)
            .padding(.horizontal, 2).padding(.vertical, 8)
            .frame(maxWidth: .infinity)
        }
        .onAppear { port = String(manager.config.port) }
        .onChange(of: manager.config) { _, value in port = String(value.port); report = nil }
        .onDisappear { reveal = false }
        .confirmationDialog(app.t("轮换配对令牌？", "Rotate the pairing token?"), isPresented: $rotating) {
            Button(app.t("轮换令牌", "Rotate token"), role: .destructive) {
                reveal = false
                manager.rotateToken()
                report = nil
            }
            Button(app.t("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(app.t("旧令牌会立即失效，正在处理的批次将暂停。请将新令牌复制到过滤程序。", "The old token expires immediately. Pending syncs will pause until you pair the filter again."))
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 13, content: content)
            .frame(maxWidth: .infinity, alignment: .leading).padding(18)
            .background(.background.opacity(0.68), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(.quaternary))
    }

    private var service: some View {
        card {
            Toggle(isOn: Binding(get: { manager.config.enabled }, set: { value in
                manager.update { $0.enabled = value }
            })) {
                Label(app.t("启用本地隐私过滤", "Enable local privacy filter"), systemImage: "lock.shield")
                    .font(.headline)
            }.toggleStyle(.switch).disabled(manager.storageError)
            HStack(spacing: 8) {
                Circle().fill(manager.listening ? Color.green : .secondary).frame(width: 8, height: 8)
                Text(manager.listening ? app.t("已监听 \(address)", "Listening on \(address)") :
                     manager.config.enabled ? app.t("未监听", "Not listening") : app.t("未启用", "Off"))
                if manager.listening {
                    Text(manager.clientConnected ? app.t("● 客户端已连接", "● Client connected") :
                            app.t("○ 等待过滤程序", "○ Waiting for filter"))
                        .foregroundStyle(manager.clientConnected ? Color.green : .secondary)
                }
            }.font(.callout).textSelection(.enabled)
            HStack {
                Text(app.t("端口", "Port"))
                TextField("47890", text: $port).frame(width: 86).monospacedDigit().onSubmit { applyPort() }
                Button(manager.config.enabled ? app.t("重启服务", "Restart service") : app.t("保存端口", "Save port")) {
                    applyPort()
                }.buttonStyle(QuietPill(compact: true)).disabled(validPort == nil || manager.storageError)
                if validPort == nil {
                    Text(app.t("请输入 1024–65535", "Enter 1024–65535")).foregroundStyle(.orange).font(.caption)
                }
            }
            if manager.listenerError {
                Text(app.t("监听失败。请检查端口是否被占用，受保护来源已暂停。", "Cannot listen. Check whether the port is in use. Protected syncs are paused."))
                    .foregroundStyle(.orange)
            }
        }
    }

    private func applyPort() {
        guard let validPort else { return }
        if validPort == manager.config.port { manager.restart() }
        else { manager.update { $0.port = validPort } }
        report = nil
    }

    private var pairing: some View {
        card {
            Label(app.t("配对与授权", "Pairing & authorization"), systemImage: "key").font(.headline)
            HStack {
                Text("Bearer Token").foregroundStyle(.secondary)
                Spacer()
                Button(reveal ? app.t("隐藏", "Hide") : app.t("显示", "Show")) { reveal.toggle() }
                Button(app.t("复制", "Copy")) { copy(manager.clientToken, label: "token") }
                Button(app.t("轮换", "Rotate")) { rotating = true }
            }.buttonStyle(QuietPill(compact: true)).disabled(manager.storageError)
            if reveal {
                Text(verbatim: manager.clientToken).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
            } else {
                Text(verbatim: "••••••••••••••••••••••••").font(.callout).foregroundStyle(.secondary)
            }
            Text(app.t("只将令牌交给可信的本机程序。程序能看到勾选来源的待过滤原文。", "Pair only a trusted local program. It can read pending records from selected sources."))
                .font(.callout).foregroundStyle(.secondary)
            Divider()
            HStack {
                Text(app.t("历史内容重检", "Recheck synced history")).font(.headline)
                Spacer()
                Button(app.t("重新检查已同步内容", "Recheck synced content")) {
                    manager.bumpPolicyVersion()
                    if !manager.storageError { rechecked = UUID() }
                }.buttonStyle(QuietPill(compact: true)).disabled(manager.storageError)
            }
            Text(app.t("修改过滤规则后，可重新检查已同步的历史记录，移除新规则不允许的内容。",
                       "After updating your filter rules, recheck previously synced records to remove newly blocked items."))
                .font(.callout).foregroundStyle(.secondary)
            if let receipt = rechecked {
                Label(app.t("已安排重检，将在下次同步时生效", "Recheck scheduled for the next sync"), systemImage: "checkmark.circle")
                    .font(.caption).foregroundStyle(.green)
                    .task(id: receipt) {
                        do { try await Task.sleep(for: .seconds(3)) } catch { return }
                        if rechecked == receipt { rechecked = nil }
                    }
            }
            Label(app.t("过滤程序离线时将暂停受保护连接器同步，绝不绕过过滤写入原文。",
                        "When the filter is offline, protected syncs pause. Unfiltered records are never saved."),
                  systemImage: "shield.lefthalf.filled")
                .font(.callout).padding(11).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func title(_ id: String) -> String {
        if id == "wecom" { return app.t("企业微信", "WeCom") }
        if id == "codex-remote" { return app.t("远程 Codex", "Remote Codex") }
        return ConnectorInfo.catalog.first(where: { $0.id == id })?.title(app.english) ?? id
    }

    private var scope: some View {
        card {
            HStack {
                Label(app.t("受保护来源", "Protected sources"), systemImage: "checklist").font(.headline)
                Spacer()
                Button(app.t("全选", "Select all")) { setSources(Set(ConnectorFilterConfig.sources)) }
                Button(app.t("清空", "Clear all")) { setSources([]) }
            }.buttonStyle(QuietPill(compact: true))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), alignment: .leading)], alignment: .leading, spacing: 12) {
                ForEach(ConnectorFilterConfig.sources, id: \.self) { id in
                    Toggle(isOn: Binding(
                        get: { manager.config.enabledSources.contains(id) },
                        set: { enabled in
                            var sources = Set(manager.config.enabledSources)
                            if enabled { sources.insert(id) } else { sources.remove(id) }
                            setSources(sources)
                        }
                    )) {
                        HStack(spacing: 7) {
                            ConnectorLogo(id: id == "codex-remote" ? "codex" : id, size: 18)
                            Text(title(id))
                        }
                    }.toggleStyle(.checkbox).help(id)
                }
            }
            Text(app.t("仅勾选的来源经过过滤。未勾选的来源仍按原设置同步。", "Only selected sources use this filter. Other sources keep their existing sync settings."))
                .font(.callout).foregroundStyle(.secondary)
        }.disabled(manager.storageError)
    }

    private func setSources(_ selected: Set<String>) {
        manager.update { config in
            let extra = config.enabledSources.filter { !ConnectorFilterConfig.sources.contains($0) }
            config.enabledSources = ConnectorFilterConfig.sources.filter(selected.contains) + extra
        }
    }

    private func metric(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(name).foregroundStyle(.secondary).font(.caption)
            Text(value).font(.title3.weight(.medium)).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var metrics: some View {
        card {
            Label(app.t("最近一批", "Last batch"), systemImage: "chart.bar").font(.headline)
            let counts = manager.lastBatch
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], spacing: 12) {
                metric(app.t("已处理", "Processed"), String(counts.received))
                metric(app.t("保留", "Kept"), String(counts.kept))
                metric(app.t("已过滤", "Dropped"), String(counts.dropped))
                metric(app.t("最近活动", "Last active"),
                       (manager.clientLastSeen ?? counts.lastProcessedAt)?.formatted(date: .abbreviated, time: .standard) ?? "—")
            }
            if !manager.stats.isEmpty {
                DisclosureGroup(app.t("近 24 小时 · 按来源", "Last 24 hours by source")) {
                    ForEach(manager.stats.keys.sorted(), id: \.self) { id in
                        if let value = manager.stats[id] {
                            HStack {
                                Text(title(id))
                                Spacer()
                                Text(app.t("处理 \(value.received) · 保留 \(value.kept) · 过滤 \(value.dropped)",
                                           "\(value.received) processed · \(value.kept) kept · \(value.dropped) dropped"))
                            }.font(.callout).monospacedDigit().padding(.top, 5)
                        }
                    }
                }
            }
        }
    }

    private var api: String {
        """
        http://\(address)
        GET /v1/filter/batches/next?wait_ms=25000
        Authorization: Bearer <token>
        200  X-Batch, X-Lease, X-Policy, X-Count, X-Source, X-Scope
        204  No Content
        {"id":"test-1","rev":1,"text":"public"}
        {"id":"test-2","rev":1,"text":"private"}

        POST /v1/filter/batches/{batch}/result
        Authorization: Bearer <token>
        Content-Type: application/x-ndjson; charset=utf-8
        X-Lease: <X-Lease>
        X-Policy: <X-Policy>
        X-Keep: 10

        {"id":"test-1","rev":1,"text":"public"}
        """
    }

    private var curl: String {
        """
        base=http://\(address)/v1/filter/batches
        curl --noproxy '*' -i -H "Authorization: Bearer $TOKEN" "$base/next?wait_ms=25000"

        printf '%s\\n' '{"id":"test-1","rev":1,"text":"public"}' | \\
        curl --noproxy '*' -i "$base/$BATCH/result" -H "Authorization: Bearer $TOKEN" \\
          -H "X-Lease: $LEASE" -H "X-Policy: $POLICY" -H "X-Keep: 10" \\
          -H 'Content-Type: application/x-ndjson' --data-binary @-
        """
    }

    private var python: String {
        """
        import http.client, json, os
        token = os.environ["TOKEN"]
        auth = {"Authorization": "Bearer " + token}
        base = "/v1/filter/batches/"
        def call(method, path, headers, body=None):
            c = http.client.HTTPConnection("127.0.0.1", \(manager.config.port), timeout=35)
            try:
                c.request(method, base + path, body, headers)
                r = c.getresponse()
                return r.status, r.headers, r.read()
            finally:
                c.close()
        while True:
            status, h, data = call("GET", "next?wait_ms=25000", auth)
            if status == 204:
                continue
            if status != 200:
                raise RuntimeError(status)
            rows = data.splitlines(keepends=True)
            mask = "".join("0" if "private" in str(json.loads(x)).lower() else "1" for x in rows)
            kept = b"".join(x for x, bit in zip(rows, mask) if bit == "1")
            headers = {**auth, "X-Lease": h["X-Lease"], "X-Policy": h["X-Policy"],
                       "Content-Type": "application/x-ndjson", "X-Keep": mask}
            code, _, _ = call("POST", h["X-Batch"] + "/result", headers, kept)
            if code != 200: raise RuntimeError(code)
        """
    }

    private func snippet(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(title).font(.subheadline.weight(.medium))
                Spacer()
                Button(app.t("复制", "Copy")) { copy(value, label: title) }.buttonStyle(QuietPill(compact: true))
            }
            ScrollView(.horizontal) {
                Text(verbatim: value).textSelection(.enabled).font(.system(.caption, design: .monospaced)).padding(10)
            }.background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 9))
        }
    }

    private var documentation: some View {
        card {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 14) {
                    Text("X-Policy: " + manager.config.policyVersion).monospaced().textSelection(.enabled)
                    Text(app.t("每次领取一批，最多等待 30 秒。按原顺序逐行原样回传，包括行尾换行。每条对应一位，1 保留，0 丢弃。全部丢弃时提交全 0 和空正文。409 表示租约或策略冲突，422 表示结果不符合原始批次。",
                               "Lease one batch at a time and wait up to 30 seconds. Return unchanged lines in order, including each newline. Use 1 to keep and 0 to drop. All zeros plus an empty body drop the entire batch. 409 indicates a lease or policy conflict. 422 indicates an invalid result."))
                    snippet(app.t("HTTP 接口", "HTTP API"), api)
                    Text(app.t("先设置环境变量 TOKEN。curl 示例使用自测数据，请将 BATCH、LEASE 和 POLICY 替换为领取时的响应头。Python 示例仅丢弃含 private 的记录，使用真实数据前请先替换规则。",
                               "Set the TOKEN environment variable. For the curl self-test, set BATCH, LEASE and POLICY from the response headers. The Python example drops only records containing “private”. Replace the rule before processing real data."))
                    snippet("curl", curl)
                    snippet("Python 3", python)
                }.font(.callout).padding(.top, 10)
            } label: {
                Label(app.t("API 文档与示例", "API documentation & examples"), systemImage: "chevron.left.forwardslash.chevron.right")
                    .font(.headline)
            }
        }
    }

    private func copy(_ text: String, label: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if pasteboard.setString(text, forType: .string) { copied = label }
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button(app.t("测试连接", "Test connection")) {
                    testing = true
                    report = nil
                    Task {
                        report = await manager.runLoopbackSelfTest()
                        testing = false
                    }
                }.disabled(testing || manager.storageError)
                Button(app.t("复制 API 信息", "Copy API info")) { copy(api, label: "API") }
                if testing { ProgressView().controlSize(.small) }
                if !copied.isEmpty { Text(app.t("已复制 \(copied)", "Copied \(copied)")).foregroundStyle(.secondary) }
            }.buttonStyle(QuietPill(compact: true))
            if let report {
                let kind = report.external ? app.t("外部过滤程序", "External filter") : app.t("隔离回环自测", "Isolated loopback test")
                let outcome = report.success ? app.t("通过", "Passed") : app.t("失败", "Failed")
                Text("\(kind) · \(outcome) · \(report.latencyMS) ms" + (report.status > 0 ? " · HTTP \(report.status)" : ""))
                    .foregroundStyle(report.success ? Color.green : .orange)
            }
        }
    }
}
