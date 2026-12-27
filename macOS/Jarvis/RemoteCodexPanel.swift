import SwiftUI

enum RemoteCodexSyncBridge {
    static func registerArgs(for profile: RemoteServerProfile) -> [String] {
        var args = [
            "codex-remote", "add",
            "--server-id", profile.id,
            "--ssh-host", profile.destination,
            "--label", profile.label,
            "--codex-dir", profile.codexDataDir.isEmpty ? "~/.codex" : profile.codexDataDir,
        ]
        if profile.sshAlias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if profile.port != 22 { args += ["--ssh-port", String(profile.port)] }
            if !profile.username.isEmpty { args += ["--ssh-user", profile.username] }
            if !profile.identityFile.isEmpty { args += ["--identity-file", profile.identityFile] }
            if !profile.proxyJump.isEmpty { args += ["--proxy-jump", profile.proxyJump] }
        }
        if !profile.syncRemoteCodex { args.append("--disabled") }
        return args
    }

}

struct RemoteCodexConnectorCard: View {
    @EnvironmentObject private var app: JarvisStore
    @ObservedObject private var store = RemoteHostStore.shared
    @ObservedObject private var hub = ConnectorHub.shared
    @State private var showExamples = false
    let servers: [String: ConnectorInfo.RemoteCodexStatus]

    private func t(_ zh: String, _ en: String) -> String { app.t(zh, en) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            DisclosureGroup(isExpanded: $showExamples) {
                VStack(alignment: .leading, spacing: 6) {
                    exampleRow(t("默认数据根目录", "Default Codex root"), "~/.codex")
                    exampleRow(t("Linux 常见路径", "Linux default"), "/home/<user>/.codex  ·  /root/.codex")
                    exampleRow(t("自定义目录示例", "Custom profile"), "/data/dev/codex-profile")
                    exampleRow(t("会话日志位置", "Session logs"), "~/.codex/sessions/2026/12/26/rollout-*.jsonl")
                    exampleRow(t("归档会话目录", "Archived sessions"), "~/.codex/archived_sessions/")
                    exampleRow(t("Work 项目目录（独立）", "Work project dir (separate)"), "/srv/projects/demo")
                }
                .padding(.top, 6)
            } label: {
                Label(t("远端 Codex 目录示例与说明", "Remote Codex directory examples"), systemImage: "folder.badge.questionmark")
                    .font(.callout.weight(.medium))
            }

            Divider()

            HStack {
                Text(t("已配置服务器", "Configured servers")).font(.callout.weight(.medium))
                Spacer()
                Button {
                    store.openSettings = true
                    app.showSettings = true
                } label: {
                    Label(t("管理远程服务器", "Manage servers"), systemImage: "gearshape")
                }
                .buttonStyle(.link).font(.caption)
            }

            if store.profiles.isEmpty {
                Text(
                    t(
                        "尚未添加远程服务器。请先在「设置 → 远程服务器」导入 SSH 主机，再开启同步。",
                        "No remote servers configured yet. Add an SSH host in Settings → Remote Servers first."
                    )
                )
                .font(.caption).foregroundStyle(Aizuri.secondary)
            } else {
                ForEach(store.profiles) { profile in
                    let status = servers[profile.id]
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(profile.label).font(.callout.weight(.medium)).lineLimit(1)
                            Text(profile.endpoint + "  ·  " + (profile.resolvedCodexHome ?? profile.codexDataDir))
                                .font(.caption2.monospaced()).foregroundStyle(Aizuri.secondary).lineLimit(1).truncationMode(.middle)
                            serverStatus(status, profile: profile)
                        }
                        Spacer()
                        if hub.busyRemoteServerID == profile.id {
                            ProgressView().controlSize(.small)
                        } else {
                            Button(t("探测", "Probe")) {
                                runServerAction(profile, probe: true)
                            }.controlSize(.small).disabled(!profile.sshEnabled || hub.busyID != nil)
                            Button(t("同步", "Sync")) {
                                runServerAction(profile, probe: false)
                            }.controlSize(.small).buttonStyle(.borderedProminent)
                                .disabled(!profile.sshEnabled || hub.busyID != nil)
                        }
                    }
                    .padding(8).background(Aizuri.well, in: .rect(cornerRadius: 6))
                }
            }

            Text(
                t(
                    "只增量同步纯文本对话；附件与大文件仅保留远端路径引用（jarvis-remote://），不占用 Mac 存储空间。开启本地隐私过滤器时，内容先经过滤再入库。",
                    "Syncs plain-text transcripts incrementally. Attachments stay as remote references (jarvis-remote://) without copying large files. Filtered before storage when the privacy filter is active."
                )
            )
            .font(.caption).foregroundStyle(Aizuri.secondary).fixedSize(horizontal: false, vertical: true)

        }
        .padding(14)
        .printSurface(Aizuri.field)
        .onAppear { hub.refresh() }
    }

    private func serverStatus(_ status: ConnectorInfo.RemoteCodexStatus?, profile: RemoteServerProfile) -> some View {
        HStack(spacing: 8) {
            if status?.failed == true {
                Label(t("同步失败", "Sync failed"), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Aizuri.warning)
            }
            if let date = status?.lastSync {
                let stamp = date.formatted(Date.FormatStyle(date: .abbreviated, time: .standard).locale(app.locale))
                Text(t("最近成功同步 \(stamp)", "Last successful sync \(stamp)")).monospacedDigit()
            } else if status?.failed != true {
                Text(status == nil && !profile.syncRemoteCodex
                     ? t("未启用同步", "Sync off") : t("尚未同步", "Not synced yet"))
            }
        }
        .font(.caption).foregroundStyle(Aizuri.secondary)
    }

    private func exampleRow(_ label: String, _ path: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).font(.caption).foregroundStyle(Aizuri.secondary).frame(width: 145, alignment: .leading)
            Text(verbatim: path).font(.caption.monospaced()).textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }

    private func runServerAction(_ profile: RemoteServerProfile, probe: Bool) {
        var updated = profile
        if !updated.syncRemoteCodex {
            updated.syncRemoteCodex = true
            guard store.save(updated) else {
                app.flash(t("无法保存服务器设置。", "Could not save server settings."))
                return
            }
        }
        hub.perform(.remoteCodex(updated, probe: probe), id: "codex-remote", project: app.projectRoot, english: app.english)
    }
}
