import CryptoKit
import SwiftUI

/// Only inspect the dedicated locations owned by the recording apps. A saved
/// path always wins, even when its volume is offline. Never search the drive.
struct RecordingFolder: Equatable, Sendable {
    let source: String
    let url: URL
    let custom: Bool
    static func standard(_ id:String,home:URL=FileManager.default.homeDirectoryForCurrentUser)->URL? {
        let path:String
        switch id {
        case "just-press-record": path="Library/Mobile Documents/iCloud~com~openplanetsoftware~just-press-record/Documents"
        case "oddot-pulse":
            let watch = home.appendingPathComponent("Library/Application Support/Oddot/watch")
            return WatchSyncConfig.load(from: watch, fileManager: .default).documentsURL(homeURL: home)
                .appendingPathComponent("Recordings", isDirectory: true)
        case "tencent-meeting": path="Documents/TencentMeeting"
        case "zoom": path="Documents/Zoom"
        default: return nil
        }
        return home.appendingPathComponent(path,isDirectory:true).standardizedFileURL
    }
    init?(_ id:String, saved:String?,home:URL=FileManager.default.homeDirectoryForCurrentUser) {
        guard let base=Self.standard(id,home:home) else{return nil}
        source=id
        if let saved {
            guard saved.hasPrefix("/"),!saved.utf8.contains(0) else{return nil}
            let chosen=URL(fileURLWithPath:saved,isDirectory:true).standardizedFileURL
            guard chosen.path != "/",chosen.path != home.standardizedFileURL.path else{return nil}
            url=chosen
        } else {url=base}
        custom=url.path != base.path
    }
    var readable:Bool {
        guard let attrs=try? url.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]),
              attrs.isDirectory==true,attrs.isSymbolicLink != true else{return false}
        return FileManager.default.isReadableFile(atPath:url.path)
    }
    struct Inventory:Sendable {
        var found=0
        var unreadable=false
        var clipped=false
        var skipped:[URL]=[]
    }
    func scan(skips:Set<String>=[]) -> Inventory {
        guard readable else{return Inventory(unreadable:true)}
        let fm=FileManager.default
        let keys:Set<URLResourceKey>=[.isDirectoryKey,.isSymbolicLinkKey,.isRegularFileKey]
        var result=Inventory(),stack=[url],visited=0
        let recorder = source == "just-press-record" || source == "oddot-pulse"
        while let dir=stack.popLast() {
            guard let entries=try? fm.contentsOfDirectory(at:dir,includingPropertiesForKeys:Array(keys)) else {
                result.unreadable=true
                continue
            }
            for file in entries {
                visited+=1
                if visited>20000 || Task.isCancelled {result.clipped=true;return result}
                let name=file.lastPathComponent
                let cloud=recorder && name.hasPrefix(".") && name.hasSuffix(".icloud")
                if name.hasPrefix(".") && !cloud {continue}
                guard let attrs=try? file.resourceValues(forKeys:keys),attrs.isSymbolicLink != true else{continue}
                if attrs.isDirectory==true {
                    if !recorder || (dir==url && name.range(of:#"^\d{4}[-.]\d{2}[-.]\d{2}$"#,options:.regularExpression) != nil) {stack.append(file)}
                    continue
                }
                guard attrs.isRegularFile==true else{continue}
                let ext=(cloud ? file.deletingPathExtension():file).pathExtension.lowercased()
                if recorder {
                    guard ["m4a","wav","aif","aiff","caf","mp3"].contains(ext) else{continue}
                } else if source=="tencent-meeting" {
                    guard ext=="mp4" else{continue}
                } else {
                    guard ["m4a","mp4","vtt","srt","zoom"].contains(ext) ||
                        ["chat.txt","zoom_chat.txt","meeting_saved_chat.txt"].contains(name.lowercased()) else{continue}
                }
                result.found+=1
                if !skips.isEmpty {
                    let token=SHA256.hash(data:Data(file.path.utf8)).map{String(format:"%02x",$0)}.joined()
                    if skips.contains(token) {result.skipped.append(file)}
                }
            }
        }
        return result
    }
}

extension ConnectorInfo {
    /// Older installations recorded the directory identity in the connector database,
    /// without a path in the timer. Resume the default only when that identity matches.
    var localMeetingBound: Bool {
        guard localMeetingSync != nil, id == "zoom" || id == "tencent-meeting",
              let folder = recordingLocation else { return false }
        if timing.file != nil { return true }
        guard let localMeetingAccount else { return false }
        let name = (id == "zoom" ? "zoom-local:" : "tencent-local:") + folder.url.path
        let expected = SHA256.hash(data: Data(name.utf8)).map { String(format:"%02x",$0) }.joined()
        return expected == localMeetingAccount
    }

    func localZoomArguments(_ folder:String)->[String] {
        [id,"sync","--local","--folder",folder] + (zoomLocalCalendar ? ["--calendar"] : [])
            + (zoomLocalActivity ? ["--usage"] : [])
    }
    var recordingLocation:RecordingFolder? {
        if id=="just-press-record" || id=="oddot-pulse" {
            let file=ConnectorBridge.home.appendingPathComponent(id+"/settings.json")
            if FileManager.default.fileExists(atPath:file.path) {
                guard let path=ConnectorBridge.statusFile(file)["folder"] as? String else{return nil}
                return RecordingFolder(id,saved:path)
            }
            if connected {return nil}
        }
        return RecordingFolder(id,saved:timing.file)
    }
}

struct RecordingFolderPreview:View {
    @EnvironmentObject var app:OddotStore
    @Environment(\.scenePhase) var phase
    let location:RecordingFolder
    var skips:[String]=[]
    var refresh:Date?
    @State private var inventory:RecordingFolder.Inventory?
    @State private var nonce=0
    @State private var waitingForPermission=false
    var body:some View {
        HStack(spacing:9) {
            Image(systemName:"folder").foregroundStyle(app.accent)
            VStack(alignment:.leading,spacing:4) {
                HStack {
                    Text(location.custom ? app.t("自定义目录","Custom folder"):app.t("默认目录","Default folder")).fontWeight(.medium)
                    if let snapshot=inventory {
                        if snapshot.unreadable {
                            Text(app.t("目录不可用，请检查下载和访问权限。","Folder unavailable. Check downloads and access.")).foregroundStyle(Aizuri.warning)
                        } else {
                            Text(app.t("找到 \(snapshot.found)\(snapshot.clipped ? "+":"") 个文件","Found \(snapshot.found)\(snapshot.clipped ? "+":"") files")).foregroundStyle(Aizuri.secondary)
                        }
                    } else if waitingForPermission {
                        Text(app.t("正在等待读取文件夹，请检查系统授权弹窗。", "Waiting for the folder. Check for a macOS permission prompt."))
                            .foregroundStyle(Aizuri.warning)
                    } else { ProgressView().controlSize(.mini) }
                }
                Text(verbatim:location.source=="just-press-record" && !location.custom
                    ? app.t("iCloud 云盘 › Just Press Record","iCloud Drive › Just Press Record")
                    : location.source=="oddot-pulse" && !location.custom
                        ? app.t("iCloud 云盘 › Oddot Pulse › Recordings","iCloud Drive › Oddot Pulse › Recordings")
                        : (location.url.path as NSString).abbreviatingWithTildeInPath)
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(Aizuri.secondary).help(location.url.path)
                    .textSelection(.enabled)
            }
            Spacer()
            if waitingForPermission || inventory?.unreadable == true,
               let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
                Link(app.t("检查权限","Check access"), destination:url).fixedSize()
            }
            if let snapshot=inventory,!snapshot.skipped.isEmpty {
                Button(app.t("定位异常文件","Show skipped files")){
                    NSWorkspace.shared.activateFileViewerSelecting(snapshot.skipped)
                }.buttonStyle(.link)
            }
            Button {nonce+=1} label:{Image(systemName:"arrow.clockwise")}.buttonStyle(.borderless)
                .help(app.t("重新检查目录","Check folder again"))
            Button {NSWorkspace.shared.activateFileViewerSelecting([location.url])} label:{Image(systemName:"folder.badge.gearshape")}
                .buttonStyle(.borderless).help(app.t("在访达中显示","Show in Finder"))
                .disabled(inventory?.unreadable != false)
        }.font(.caption)
        .onChange(of:phase){ _,phase in if phase == .active {nonce+=1} }
        .task(id:[location.url.path,String(nonce),String(refresh?.timeIntervalSince1970 ?? 0)]+skips) {
            inventory=nil
            waitingForPermission=false
            let timer = Task { @MainActor in
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                if !Task.isCancelled && inventory == nil { waitingForPermission=true }
            }
            defer { timer.cancel() }
            let location=location,skip=Set(skips)
            let job=Task.detached(priority:.utility) {location.scan(skips:skip)}
            let found=await withTaskCancellationHandler { await job.value } onCancel:{job.cancel(); timer.cancel()}
            if !Task.isCancelled {waitingForPermission=false;inventory=found}
        }
    }
}
