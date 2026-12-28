import AppKit
import SwiftUI

/// Separate from the fast source refresh. One long recording must not block other sources.
@MainActor final class RecordingSync: ObservableObject {
    static let shared = RecordingSync(sourceID: id)
    static let pulse = RecordingSync(sourceID: pulseID)
    nonisolated static let id = "just-press-record"
    nonisolated static let pulseID = "oddot-pulse"
    nonisolated static let allIDs: Set<String> = [id, pulseID]
    nonisolated static func isRecordingSource(_ sourceID: String) -> Bool { allIDs.contains(sourceID) }
    static func worker(for sourceID: String) -> RecordingSync {
        sourceID == pulseID ? pulse : shared
    }

    let sourceID: String
    var directory: URL { ConnectorBridge.home.appendingPathComponent(sourceID) }
    static let directory = ConnectorBridge.home.appendingPathComponent(id)
    @Published private(set) var busy = false
    @Published private(set) var failed = false
    @Published private(set) var missingClient = false
    private var started = Date.distantPast

    init(sourceID: String = RecordingSync.id) {
        self.sourceID = sourceID
    }

    static func hasStarted(_ root: URL = ConnectorBridge.home) -> Bool {
        let file = root.appendingPathComponent("dreaming/initial-v1.json")
        struct Progress: Decodable { let status: String }
        guard let bytes = try? LocalConnector.read(file, max: 32 * 1024 * 1024),
            let item = try? JSONDecoder().decode(Progress.self, from: bytes)
        else { return false }
        if item.status == "completed" { return true }
        return ["running", "partial", "waiting"].contains(item.status)
            && (try? DreamSetup.load(root.appendingPathComponent("desktop")))?.stage == .authorized
    }

    var status: [String: Any] {
        ConnectorBridge.statusFile(directory.appendingPathComponent("status.json"))
    }
    static func fullMemory(_ root: URL = ConnectorBridge.home, sourceID: String = id) -> Bool {
        ConnectorBridge.statusFile(root.appendingPathComponent(sourceID + "/settings.json"))["memoryAccess"] as? String
            == "full"
    }

    /// A previous spelling-only grant never becomes an edit grant on upgrade.
    func setMemory(_ enabled: Bool, hub: ConnectorHub) {
        do {
            let url = hub.root.appendingPathComponent(sourceID + "/settings.json")
            let data = try LocalConnector.read(url, max: 64 * 1024)
            guard var config = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                config["folder"] is String
            else { throw MemoryTools.Issue.unavailable }
            config["memoryAccess"] = enabled ? "full" : "off"
            config["memoryHints"] = false
            config["memoryGrant"] = UUID().uuidString
            try JSONSerialization.data(withJSONObject: config).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            failed = false
            hub.refresh()
        } catch { failed = true }
    }
    func tick(hub: ConnectorHub, app: OddotStore) {
        guard let item = hub.items.first(where: { $0.id == sourceID }), item.timed, !busy,
            Self.fullMemory(hub.root, sourceID: sourceID) || Self.hasStarted(hub.root)
        else { return }
        let report = status
        let receipt = RecordingReceipt(report, folder: directory)
        guard !receipt.running, !FileManager.default.fileExists(atPath: directory.appendingPathComponent("disabled").path)
        else { return }
        let saved = ConnectorBridge.timestamp(report["time"]) ?? .distantPast
        let last = max(saved, started)
        let resume = receipt.interrupted && receipt.problems.isEmpty && started < saved
        guard resume || Date().timeIntervalSince(last) >= item.syncInterval || last > Date().addingTimeInterval(60) else {
            return
        }
        run(hub: hub, app: app, connect: false, automatic: true)
    }
    func run(
        hub: ConnectorHub, app: OddotStore, connect: Bool, folder: URL? = nil, automatic: Bool = false,
        fullMemory: Bool = false
    ) {
        guard !busy, let executable = Bundle.main.executableURL, ConnectorRuntime.installed,
            let item = hub.items.first(where: { $0.id == sourceID }), item.selected, !item.paused,
            item.connected || connect
        else { return }
        let useMemory = connect ? fullMemory : Self.fullMemory(hub.root, sourceID: sourceID)
        let canListen = useMemory || Self.hasStarted(hub.root)
        guard connect || canListen else { return }
        missingClient = canListen && WorkBridge.resolve("codex") == nil
        guard !missingClient else {
            started = Date()
            return
        }
        busy = true
        failed = false
        started = canListen ? Date() : .distantPast
        let cliSource = sourceID
        Task {
            func command(_ args: [String], memory: RecordingMemory? = nil) async -> Bool {
                await Task.detached(priority: .utility) {
                    let proc = Process()
                    proc.executableURL = executable
                    proc.arguments = ["--connector", "--cli", cliSource] + args
                    proc.standardError = FileHandle.nullDevice
                    if let memory { return await memory.run(proc) }
                    proc.standardInput = FileHandle.nullDevice
                    proc.standardOutput = FileHandle.nullDevice
                    return await RecordingMemory.runProcess(proc)
                }.value
            }
            var result = true
            if connect {
                result = await command(
                    ["connect", "--confirm-audio"] + (fullMemory ? ["--full-memory"] : [])
                        + (folder.map { ["--folder", $0.path] } ?? []))
            }
            if result && canListen {
                let args = ["sync"] + (automatic ? ["--automatic"] : [])
                if useMemory {
                    if let service = try? RecordingMemory(app: app, sourceID: cliSource) {
                        result = await command(args + ["--memory-service"], memory: service)
                    } else {
                        result = false
                    }
                } else {
                    result = await command(args)
                }
            }
            busy = false
            failed = !result
            hub.refresh()
        }
    }
}

struct RecordingControls<Leading: View>: View {
    @EnvironmentObject var app: OddotStore
    @ObservedObject private var worker: RecordingSync
    let hub: ConnectorHub
    let item: ConnectorInfo
    @ViewBuilder let leading: () -> Leading
    @State private var confirm = false
    @State private var folder: URL?
    @State private var newConnectionMemory = true
    @State private var confirmMemory = false
    init(hub: ConnectorHub, item: ConnectorInfo, @ViewBuilder leading: @escaping () -> Leading) {
        self.hub = hub
        self.item = item
        self.leading = leading
        _worker = ObservedObject(wrappedValue: RecordingSync.worker(for: item.id))
    }
    private var full: Bool { item.connected ? RecordingSync.fullMemory(hub.root, sourceID: item.id) : newConnectionMemory }
    private var ready: Bool { full || RecordingSync.hasStarted(hub.root) }
    private var accessInfo: String {
        app.t(
            "录音服务可独立查询全部记忆（含私密和冷冻项），向已登录的 Codex 发送所需片段，并根据录音新增或修改记忆。无需等待 Dreaming。",
            "The recording service can independently read all memories, including private and frozen entries, send relevant excerpts to your signed-in Codex client, and add or update memories from audio. It does not wait for Dreaming."
        )
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if item.selected {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(
                        app.t("录音可查询全部记忆并新增、修改", "Let recordings read and update all memories"),
                        isOn: Binding(
                            get: { full },
                            set: { enabled in
                                if !item.connected {
                                    newConnectionMemory = enabled
                                } else if enabled {
                                    confirmMemory = true
                                } else {
                                    worker.setMemory(false, hub: hub)
                                }
                            })
                    ).toggleStyle(.checkbox).font(.callout).disabled(worker.busy && !full)
                    if full {
                        Text(accessInfo).font(.caption).foregroundStyle(Aizuri.secondary).fixedSize(
                            horizontal: false, vertical: true)
                    } else if item.connected
                        && ConnectorBridge.statusFile(
                            hub.root.appendingPathComponent(item.id + "/settings.json"))["memoryHints"]
                            as? Bool == true
                    {
                        Text(app.t("保留此前的非私密术语辅助授权。", "Your earlier non-private spelling grant remains active."))
                            .font(.caption)
                    }
                    if worker.failed && item.connected {
                        Text(
                            app.t(
                                "本次录音操作未完成，请核对授权和同步状态。",
                                "Recording operation incomplete. Check authorization and sync status.")
                        ).font(.caption).foregroundStyle(Aizuri.warning)
                    }
                }
                .alert(app.t("允许录音服务读写记忆？", "Allow recording memory access?"), isPresented: $confirmMemory) {
                    Button(app.t("取消", "Cancel"), role: .cancel) {}
                    Button(app.t("允许", "Allow")) { worker.setMemory(true, hub: hub) }
                } message: {
                    Text(accessInfo)
                }
            }
            if worker.missingClient && item.selected {
                Label(
                    app.t(
                        "未找到 Codex。请先安装支持原生音频的 Codex 客户端，在「设置 → 智能体接入」确认登录和模型权限后重试。",
                        "Install an audio-capable Codex client. Check sign-in and model access in Settings → Agent setup, then retry."
                    ),
                    systemImage: "exclamationmark.triangle"
                ).font(.callout).foregroundStyle(Aizuri.warning)
            }
            HStack(spacing: 8) {
                leading()
                actions.disabled(hub.busyID != nil)
            }
        }
        .alert(app.t("允许 Astra 6.3 听取录音？", "Allow Astra 6.3 to process audio?"), isPresented: $confirm) {
            Button(app.t("取消", "Cancel"), role: .cancel) {}
            Button(ready ? app.t("连接并听取", "Connect and listen") : app.t("连接并等待", "Connect and wait")) {
                worker.run(hub: hub, app: app, connect: true, folder: folder, fullMemory: full)
            }
        } message: {
            let lead: String = ready
                ? ""
                : app.t(
                    "现在只连接目录。首次 Dreaming 启动后，转写与整理可以并行。\n",
                    "Only the folder is connected now. Transcription can run alongside First Dream once it starts.\n"
                )
            let access = full ? accessInfo + "\n" : ""
            let defaultLabel = item.id == RecordingSync.pulseID
                ? "iCloud Drive / Oddot Pulse / Recordings"
                : "iCloud Drive / Just Press Record"
            let path = folder?.path ?? defaultLabel
            let message = app.t(
                "读取此目录已有和新增的录音，保留本地原件，通过已登录的 Codex 将音频发送至 Astra 6.3。可能消耗额度。请确认有权处理这些录音。更换目录会保留历史归档。",
                "Keep local copies and send existing and new recordings to Astra 6.3 via your signed-in Codex account. Usage may apply. Confirm permission to process these recordings. Changing folders keeps prior archives."
            )
            Text(lead + access + path + "\n" + message)
        }
    }

    @ViewBuilder private var actions: some View {
        if worker.busy || item.recordingRunning {
            ProgressView().controlSize(.small)
            Text(app.t("正在听取…", "Listening…")).font(.callout)
        } else if item.selected {
            if item.recordingLocation?.custom == true {
                Button(app.t("恢复默认", "Use default")) {
                    folder = RecordingFolder.standard(item.id)
                    confirm = true
                }
                .buttonStyle(QuietPill(compact: true))
            }
            Button(app.t("修改目录", "Change folder")) {
                let picker = NSOpenPanel()
                picker.directoryURL = item.recordingLocation?.url
                picker.canChooseFiles = false
                picker.canChooseDirectories = true
                picker.allowsMultipleSelection = false
                if picker.runModal() == .OK, let url = picker.url {
                    folder = url
                    confirm = true
                }
            }.buttonStyle(QuietPill(compact: true))
            if item.connected && !ready {
                Label(
                    app.t("已连接，首次 Dreaming 开始后转写", "Connected · transcription starts with First Dream"),
                    systemImage: "clock"
                )
                .foregroundStyle(Aizuri.secondary).font(.callout)
            } else {
                Button(item.connected
                    ? (item.recordingInterrupted ? app.t("继续转写", "Resume transcription") : app.t("立即同步", "Sync now"))
                    : app.t("连接录音", "Connect recordings")) {
                    if item.connected {
                        worker.run(hub: hub, app: app, connect: false)
                    } else {
                        folder = item.recordingLocation?.url
                        confirm = true
                    }
                }.buttonStyle(ConnectorPrimary())
            }
        }
    }
}

struct RecordingSummary: View {
    @EnvironmentObject var app: OddotStore
    @ObservedObject private var worker: RecordingSync
    init(sourceID: String = RecordingSync.id) {
        _worker = ObservedObject(wrappedValue: RecordingSync.worker(for: sourceID))
    }
    var body: some View {
        TimelineView(.periodic(from: .now, by: worker.busy ? 5 : 60)) { _ in
            summary(worker.status)
        }
    }
    @ViewBuilder private func summary(_ info: [String: Any]) -> some View {
        let receipt = RecordingReceipt(info, folder: worker.directory)
        let total = info["files"] as? Int ?? 0
        let count = info["completed"] as? Int ?? 0
        let lines = info["lines"] as? Int ?? 0
        let waiting = info["waiting"] as? Int ?? 0
        let undated = info["undated"] as? Int ?? 0
        let created = info["memory_created"] as? Int ?? 0
        let updated = info["memory_updated"] as? Int ?? 0
        let skipped = info["memory_skipped"] as? Int ?? 0
        let errors = receipt.problems.joined(separator: ", ")
        let segments = info["segments"] as? Int ?? 0
        let progress = receipt.running || worker.busy ? app.t("转写中", "Transcribing")
            : receipt.interrupted ? app.t("进度已保存", "Progress saved") : app.t("已听取", "Processed")
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(
                    app.t(
                        "\(progress) · \(count)/\(total) 份 · \(segments) 段 · \(lines) 句",
                        "\(progress) · \(count)/\(total) files · \(segments) clips · \(lines) lines")
                )
                .monospacedDigit()
                Spacer()
                Button(app.t("逐字稿", "Transcripts")) { open("transcripts") }
                Button(app.t("原始录音", "Originals")) { open("originals") }
            }.font(.caption).buttonStyle(.link)
            if waiting + undated > 0 {
                Text(app.t("等待下载或写入 \(waiting) 份 · 时间未知 \(undated) 份",
                           "Waiting for download or save \(waiting) · Undated \(undated)"))
                    .font(.caption).foregroundStyle(Aizuri.secondary)
            }
            if let monitored = info["watch_monitored_sec"] as? Double,
               let kept = info["watch_kept_sec"] as? Double,
               monitored > 1 {
                let saved = Int((max(0, min(1, 1.0 - kept / monitored)) * 100.0).rounded())
                let watchClips = info["watch_clips"] as? Int ?? 0
                Text(
                    app.t(
                        "奇异点 Pulse 人声过滤 · \(watchClips) 段 · 监听 \(Int((monitored / 60).rounded())) 分钟 → 仅处理 \(Int((kept / 60).rounded())) 分钟（省 \(saved)%）",
                        "Oddot Pulse speech filter · \(watchClips) clips · \(Int((monitored / 60).rounded()))m → \(Int((kept / 60).rounded()))m (-\(saved)%)"
                    )
                )
                .font(.caption).foregroundStyle(Aizuri.jade)
            }
            if created + updated + skipped > 0 {
                Text(
                    app.t(
                        "本次录音记忆 · 新增 \(created) · 修改 \(updated) · 未采用 \(skipped)",
                        "Recording memories · \(created) added · \(updated) updated · \(skipped) skipped")
                ).font(.caption).foregroundStyle(Aizuri.secondary)
                if let unmatched = info["memory_quote_mismatch"] as? Int, unmatched > 0 {
                    Text(app.t(
                        "其中 \(unmatched) 条未在本段逐字稿中匹配到原话，已保留逐字稿。",
                        "\(unmatched) proposed changes had no matching quote. The transcript is saved."
                    )).font(.caption).foregroundStyle(Aizuri.secondary)
                }
            }
            Text(
                app.t(
                    "暂停后保留原件和逐字稿，停止发送新片段。",
                    "Switching off stops new segments and keeps originals and transcripts.")
            )
            .font(.caption).foregroundStyle(Aizuri.secondary)
            if let skipped = info["incomplete"] as? Int, skipped > 0 {
                Label(
                    app.t(
                        "\(skipped) 份录音文件不完整，已保留原件。文件更新后会自动复查，也可点「立即同步」重试。",
                        "Skipped \(skipped) incomplete recordings. Originals are intact. Changed files will be checked again."
                    ), systemImage: "exclamationmark.triangle"
                )
                .font(.caption).foregroundStyle(Aizuri.warning)
            }
            if !errors.isEmpty {
                Text(diagnosis(errors) + " · " + errors).font(.caption).foregroundStyle(Aizuri.warning)
            }
        }
    }
    private func diagnosis(_ errors: String) -> String {
        if errors.contains("manual_retry") {
            return app.t("有录音多次处理失败，请手动重试。", "Some recordings failed repeatedly. Retry manually.")
        }
        if errors.contains("media_unavailable") {
            return app.t(
                "录音未能解码或导出。请检查文件是否下载完整、能否播放。",
                "Audio could not be decoded or exported. Check that the file is fully downloaded and plays.")
        }
        if errors.contains("PermissionError") || errors.contains("icloud_unavailable") {
            return app.t(
                "录音目录不可读。请检查 iCloud 同步和系统访问权限。",
                "Cannot read the recordings folder. Check iCloud sync and macOS access.")
        }
        if errors.contains("memory_") {
            return app.t(
                "录音记忆服务不可用或已撤权，已保存的转写可在恢复授权后继续同步。", "Memory access is unavailable. Resume sync after authorization.")
        }
        if errors.contains("codex") || errors.contains("astra") {
            return app.t("请检查 Codex 登录和原生音频模型是否可用。", "Check your Codex sign-in and audio model availability.")
        }
        return app.t("部分录音未完成，请检查后重试。", "Some recordings were not processed. Check and retry.")
    }
    private func open(_ name: String) {
        let url = worker.directory.appendingPathComponent(name)
        NSWorkspace.shared.open(FileManager.default.fileExists(atPath: url.path) ? url : worker.directory)
    }
}
