import Foundation
import AppKit

/// A single native conversation. Ownership follows the actual provider ID
/// across catalog refreshes, including an interrupted first submission.
@MainActor final class DesktopChannel {
    let id:String
    let provider:WorkAgent
    let folder:URL
    var name:String
    var updated:Date
    var options:WorkOptions
    var access:WorkAccess = .restricted
    private(set) var record:DesktopRecord?
    private(set) var live:WorkRPC?
    private var submitted=false
    private static var inUse=Set<String>()
    init(_ provider:WorkAgent, folder:URL, record:DesktopRecord?=nil) {
        self.provider=provider
        self.folder=folder
        self.record=record
        self.id=record?.managedID ?? ("jarvis_session_id:"+UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased())
        self.name=record?.title ?? provider.title
        self.updated=record?.updated ?? Date()
        self.options=(provider == .dsh && record != nil) ? .standard(.dsh) : WorkOptions.load(provider,.standard)
    }
    func refresh(_ item:DesktopRecord) {
        guard item.native==record?.native, item.provider==provider else{return}
        record=item
        name=item.title
        updated=max(updated,item.updated)
    }
    var entry:NativeDestinations.Entry {
        .init(id:id,name:name,provider:provider,orca:nil,desktop:nil,channel:self)
    }
    var available:Bool { !submitted || record != nil || live != nil }
    private func note(_ driver:WorkRPC, _ text:String) {
        guard record==nil,let sid=driver.desktopSessionID else{return}
        name=DesktopCatalog.name(text,fallback:provider.title)
        record=DesktopRecord(provider:provider,native:sid,title:name,folder:folder,updated:Date())
    }
    func send(_ text:String, observer:DesktopObservation?, progress:((WorkDelivery?)->Void)?,
              allowed:@escaping @MainActor ()->Bool) async throws -> String {
        try Task.checkCancellation()
        guard provider != .claude,allowed(),available,live==nil else {throw WorkIssue.authorization}
        var originalModel:String?
        if provider == .dsh,let record {originalModel = try await DSHHistory.validateResume(record,access:access)}
        guard allowed(),live==nil else {throw WorkIssue.authorization}
        var isDir:ObjCBool=false
        guard FileManager.default.fileExists(atPath:folder.path,isDirectory:&isDir),isDir.boolValue else{throw WorkIssue.launch}
        let claim=record?.managedID ?? id
        guard Self.inUse.insert(claim).inserted else{throw WorkIssue.authorization}
        defer { Self.inUse.remove(claim) }
        let optionsForTurn:WorkOptions = provider == .dsh && record != nil ? .standard(.dsh) : options
        let driver=WorkRPC(agent:provider,options:optionsForTurn,access:access,folder:folder,prompt:text)
        driver.dshResumeModel=originalModel
        driver.desktopMode = .chat(record?.native)
        driver.inputDestination=observer?.destination
        driver.protectedRoot=ConnectorBridge.home
        driver.teamEnabled=false
        live=driver
        submitted=true
        updated=Date()
        var committed=false
        let args=DesktopCatalog.arguments(provider,access)
        let task=Task {
            try await WorkBridge.invoke(provider.command,args,at:folder,timeout:nil,driver:driver)
        }
        let monitor=Task { @MainActor in
            var revision:Int = -1
            var started=false
            while !Task.isCancelled {
                guard allowed() else{task.cancel();return}
                if revision != driver.version {
                    revision=driver.version
                    self.note(driver,text)
                    if driver.desktopSessionID != nil && !started {started=true;progress?(nil)}
                    observer?.receive(driver.preview,journal:driver.snapshot)
                }
                try? await Task.sleep(for:.milliseconds(100))
            }
        }
        defer {
            monitor.cancel()
            note(driver,text)
            // DSH cannot transmit a prompt until session/new has supplied its ID.
            // Keep preflight failures visible and the draft recoverable for retry.
            if provider == .dsh, record == nil { submitted=false }
            var journal=driver.snapshot
            journal.finish(committed ? .done : (Task.isCancelled || driver.wasInterrupted ? .stopped : .failed))
            observer?.receive(driver.preview,journal:journal)
            live=nil
        }
        do {
            _ = try await withTaskCancellationHandler { try await task.value } onCancel:{ task.cancel() }
        } catch {
            if driver.wasInterrupted {throw CancellationError()}
            throw error
        }
        if driver.wasInterrupted {throw CancellationError()}
        try Task.checkCancellation()
        guard allowed() else{throw WorkIssue.authorization}
        let response=try driver.result()
        guard let sid=driver.desktopSessionID,record == nil || record?.native==sid else {throw WorkIssue.noAnswer}
        committed=true
        return response
    }
}
