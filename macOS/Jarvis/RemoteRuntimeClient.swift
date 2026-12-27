import Foundation
import Network
import Darwin
import AppKit

struct RemoteDirectory: Sendable {
    let path: String
    let children: [String]
    let branch: String?
}

private final class RemoteHTTP: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor final class RemoteRuntimeClient {
    typealias Object = [String:Any]
    static let shared = RemoteRuntimeClient()
    private let store = RemoteHostStore.shared
    private let http: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]; config.httpShouldSetCookies = false
        config.urlCache = nil; config.timeoutIntervalForRequest = 40
        return URLSession(configuration:config,delegate:RemoteHTTP(),delegateQueue:nil)
    }()
    private final class Master {
        let socket: String, pin: String
        let process: Process
        init(_ socket:String, _ pin:String, _ process:Process) {
            self.socket = socket; self.pin = pin; self.process = process
        }
        deinit { if process.isRunning { process.terminate() } }
    }
    private struct Tunnel {
        let port: Int, token: String, master: Master, instance: String, remotePort: Int, deferred: Bool
        var capabilities: Set<String> = []
    }
    private var masters = [String:Master]()
    private var tunnels = [String:Tunnel]()
    private var opening = [String:Task<Tunnel,Error>]()
    private var connecting = [String:Task<Master,Error>]()
    private var bridges = [UUID:RemoteMemberBridge]()
    private static let ssh = "/usr/bin/ssh"
    private static let muxOnly = ["-F","/dev/null","-o","ProxyCommand=/usr/bin/false","-o","BatchMode=yes"]

    private var testing = [String:Task<Void,Error>]()
    private var retries = [String:Task<Void,Never>]()
    private var monitors = [String:Task<Void,Never>]()
    private var slowTimers = [String:Task<Void,Never>]()
    private var doctors = [String:Task<Void,Error>]()
    private var waking = Set<String>()
    private var idleRetries = Set<String>()
    private var restored = false
    private var wakeObserver: NSObjectProtocol?

    private init() {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName:NSWorkspace.didWakeNotification, object:nil, queue:.main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                for id in Array(self.tunnels.keys) { self.monitor(id, afterWake:true) }
            }
        }
    }

    func capabilities(_ hostID: String) -> Set<String> { store.runtimeState(hostID).capabilities }

    func restoreOnLaunch() {
        guard !restored else { return }
        restored = true
        for host in store.profiles where host.sshEnabled && host.hostKeyFingerprint != nil &&
            host.contact != .refused && host.contact != .retired {
            Task(priority:.background) {
                guard let current = try? self.allowed(host), current.hostKeyFingerprint != nil else { return }
                try? await self.testConnection(current)
            }
        }
    }

    private func begin(_ id:String, retry:Bool = false) {
        var state = store.runtimeState(id)
        state.phase = retry ? .reconnecting : .connecting
        state.nextRetryAt = nil
        state.message = ""
        store.setRuntimeState(id,state)
        guard slowTimers[id] == nil else { return }
        slowTimers[id] = Task {
            do { try await Task.sleep(for:.seconds(SshReconnectLadder.uiSlowConnectSeconds)) } catch { return }
            var state = store.runtimeState(id)
            guard state.phase == .connecting || state.phase == .reconnecting else { return }
            state.connectingSlow = true
            store.setRuntimeState(id,state)
        }
    }

    private func stopTransport(_ id:String) {
        monitors.removeValue(forKey:id)?.cancel()
        waking.remove(id)
        slowTimers.removeValue(forKey:id)?.cancel()
        opening.removeValue(forKey:id)?.cancel()
        connecting.removeValue(forKey:id)?.cancel()
        tunnels[id] = nil
        if let master = masters.removeValue(forKey:id), master.process.isRunning { master.process.terminate() }
    }

    func disconnect(_ id:String) {
        retries.removeValue(forKey:id)?.cancel()
        idleRetries.remove(id)
        testing.removeValue(forKey:id)?.cancel()
        doctors.removeValue(forKey:id)?.cancel()
        stopTransport(id)
        for (address,bridge) in bridges where bridge.server == id { closePeer(address) }
        store.runtimeStates[id] = nil
        if var profile = store.profile(id), profile.contact == .live {
            profile.contact = .unverifiable
            store.save(profile)
        }
    }

    private func allowed(_ proposed:RemoteServerProfile) throws -> RemoteServerProfile {
        guard let current = store.profile(proposed.id), current.valid, current.sshEnabled,
              current.connectionKey == proposed.connectionKey, current.contact != .retired, current.contact != .refused
        else { throw RemoteFailure.service("SSH 未授权或主机已暂停。") }
        return current
    }

    private func sessions(_ id:String) -> [WorkSession] {
        let tabs = WorkTabs.shared.participants
        return (tabs + tabs.flatMap { Array($0.workers.values) }).filter { $0.remoteServerID == id }
    }

    private func connected(_ id:String, tunnel:Tunnel) {
        retries.removeValue(forKey:id)?.cancel()
        idleRetries.remove(id)
        slowTimers.removeValue(forKey:id)?.cancel()
        var state = store.runtimeState(id)
        let recovering = state.downSince != nil
        state.phase = .connected
        state.connectingSlow = false
        state.nextRetryAt = nil
        state.message = ""
        state.downSince = nil
        state.lastConnectedAt = Date()
        state.capabilities = tunnel.capabilities
        state.deferredUpgrade = tunnel.deferred
        store.setRuntimeState(id,state)
        monitor(id)
        if recovering { resumeSessions(id) }
    }

    private func resumeSessions(_ id:String) {
        for work in sessions(id) {
            if work.active && work.remoteLiveness == .unverifiable { work.reconnectAttempt += 1 }
            work.tty.wakeRecovery()
            if work.tty.needsReconnect { work.tty.start(work) }
        }
    }

    // Only the current transport can invalidate a host. Late errors from retired
    // HTTP streams must never tear down a replacement tunnel.
    private func record(_ host:RemoteServerProfile, _ error:Error, tunnel:Tunnel? = nil) {
        let id = host.id
        guard !(error is CancellationError), var current = store.profile(id), current.sshEnabled,
              current.connectionKey == host.connectionKey, current.contact != .refused else { return }
        if let tunnel {
            guard tunnels[id]?.port == tunnel.port, tunnels[id]?.master === tunnel.master,
                  opening[id] == nil, connecting[id] == nil else { return }
            if case RemoteFailure.service = error { return }
            if case RemoteFailure.disconnected = error, waking.contains(id) { return }
        }
        var state = store.runtimeState(id)
        let now = Date()
        if state.phase == .connected, let since = state.lastConnectedAt,
           now.timeIntervalSince(since) >= SshReconnectLadder.stableConnectionSeconds { state.attempt = 0 }
        state.phase = SshReconnectLadder.classifyError(error.localizedDescription)
        if case RemoteFailure.untrusted = error {
            if state.phase == .reconnecting { state.phase = .serverReplaced }
            current.contact = .refused
        } else {
            current.contact = .unverifiable
        }
        if case RemoteFailure.service = error, state.phase == .reconnecting { state.phase = .failed }
        if current.hostKeyFingerprint == nil && state.phase == .reconnecting { state.phase = .failed }
        state.downSince = state.downSince ?? now
        state.connectingSlow = false
        state.nextRetryAt = nil
        state.message = error.localizedDescription
        state.capabilities = []
        retries.removeValue(forKey:id)?.cancel()
        stopTransport(id)
        if store.profile(id) != current { store.save(current) }
        store.setRuntimeState(id,state)
        if state.phase == .reconnecting { scheduleReconnect(for:id) }
    }

    func scheduleReconnect(for id:String) {
        var state = store.runtimeState(id)
        guard let host = store.profile(id), (try? allowed(host)) != nil, host.hostKeyFingerprint != nil,
              retries[id] == nil, opening[id] == nil, connecting[id] == nil,
              state.phase == .reconnecting, SshReconnectLadder.isRetryable(state.phase) else { return }
        guard !SshReconnectLadder.shouldGiveUp(failedHandshakes:state.attempt) else {
            state.phase = .failed
            state.nextRetryAt = nil
            state.message = "已尝试重连 \(state.attempt) 次，请检查网络后重新连接。 " + state.message
            store.setRuntimeState(id,state)
            return
        }
        let idle = !sessions(id).contains { $0.active || $0.remoteOperation != nil || $0.tty.running || $0.tty.needsReconnect }
        if idle { idleRetries.insert(id) } else { idleRetries.remove(id) }
        let delay = SshReconnectLadder.delay(attempt:state.attempt,idle:idle)
        state.attempt += 1
        state.nextRetryAt = Date().addingTimeInterval(delay)
        store.setRuntimeState(id,state)
        retries[id] = Task {
            do { try await Task.sleep(for:.seconds(delay)) } catch { return }
            guard !Task.isCancelled else { return }
            retries[id] = nil
            idleRetries.remove(id)
            guard let current = try? allowed(host), opening[id] == nil, connecting[id] == nil else { return }
            do {
                _ = try await open(current)
                if current.detectedAgents.isEmpty { try await doctor(current) }
            } catch { /* open and call record the single shared failure. */ }
        }
    }

    private func checkHealth(_ tunnel:Tunnel, host:RemoteServerProfile) async throws {
        // Older incumbents only support identity. The paged-history release
        // introduced status, but did not advertise a separate status capability.
        let supportsStatus = !tunnel.capabilities.isDisjoint(with:["status","agent.history.v1"])
        let row = try await httpCall(tunnel,supportsStatus ? "status" : "identity",timeout:6)
        guard row["server_instance_id"] as? String == tunnel.instance,
              row["host_id"] as? String == host.runtimeHostID else { throw RemoteFailure.untrusted("服务身份不匹配。") }
        if supportsStatus && row["verdict"] as? String != "ok" {
            throw RemoteFailure.disconnected("远端状态暂时无法确认。")
        }
    }

    private func monitor(_ id:String, afterWake:Bool = false) {
        guard let tunnel = tunnels[id], let host = store.profile(id) else { return }
        monitors.removeValue(forKey:id)?.cancel()
        if afterWake { waking.insert(id) } else { waking.remove(id) }
        monitors[id] = Task {
            var step = 0
            var wakeStep = 0
            while !Task.isCancelled {
                let wake = waking.contains(id)
                let delays = wake ? SshReconnectLadder.wakeProbeDelaysSeconds : SshReconnectLadder.statusProbeSeconds
                let delay = delays[min(wake ? wakeStep : step, delays.count - 1)]
                let before = Date()
                do { try await Task.sleep(for:.seconds(delay)) } catch { return }
                guard !Task.isCancelled, tunnels[id]?.master === tunnel.master, tunnels[id]?.port == tunnel.port else { return }
                if SshReconnectLadder.isClockJump(elapsed:Date().timeIntervalSince(before),expectedHeartbeat:delay) {
                    waking.insert(id)
                    wakeStep = 0
                    continue
                }
                guard opening[id] == nil, connecting[id] == nil else { continue }
                do {
                    try await checkHealth(tunnel,host:host)
                    try Task.checkCancellation()
                    guard opening[id] == nil, connecting[id] == nil else { continue }
                    if waking.remove(id) != nil { resumeSessions(id) }
                    var state = store.runtimeState(id)
                    if let since = state.lastConnectedAt, Date().timeIntervalSince(since) >= SshReconnectLadder.stableConnectionSeconds {
                        state.attempt = 0
                        store.setRuntimeState(id,state)
                    }
                    step = min(step + 1,SshReconnectLadder.statusProbeSeconds.count - 1)
                } catch {
                    guard !Task.isCancelled else { return }
                    if opening[id] != nil || connecting[id] != nil { continue }
                    if wake, case RemoteFailure.disconnected = error, wakeStep + 1 < delays.count {
                        wakeStep += 1
                        continue
                    }
                    waking.remove(id)
                    let failure:Error
                    if case RemoteFailure.service = error { failure = RemoteFailure.disconnected("远端状态检查失败。") }
                    else { failure = error }
                    record(host,failure,tunnel:tunnel)
                    return
                }
            }
        }
    }

    private static func process(_ path:String, _ args:[String]) -> Process {
        let task = Process()
        task.executableURL = URL(fileURLWithPath:path); task.arguments = args
        task.standardInput = FileHandle.nullDevice; task.standardError = FileHandle.nullDevice
        task.environment = ProcessInfo.processInfo.environment.filter {
            ["HOME","USER","LOGNAME","LANG","TMPDIR","SSH_AUTH_SOCK"].contains($0.key)
        }.merging(["PATH":"/usr/bin:/bin:/usr/sbin:/sbin"]) { _,v in v }
        return task
    }
    private func run(_ path:String, _ args:[String], timeout:Double = 20) async throws -> Data {
        let task = Self.process(path,args)
        try Task.checkCancellation()
        let worker = Task.detached(priority:.userInitiated) {
            try Task.checkCancellation()
            let output = Pipe()
            task.standardOutput = output
            try task.run()
            if Task.isCancelled && task.isRunning { task.terminate() }
            let abort = DispatchWorkItem { if task.isRunning { task.terminate() } }
            DispatchQueue.global().asyncAfter(deadline:.now()+timeout,execute:abort)
            defer { abort.cancel() }
            let data = try output.fileHandleForReading.readToEnd() ?? Data()
            task.waitUntilExit()
            try Task.checkCancellation()
            guard task.terminationStatus == 0, data.count <= 2_000_000 else {
                throw RemoteFailure.disconnected("SSH 命令未确认，请检查连接、远端 Python 及服务状态。")
            }
            return data
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
            if task.isRunning { task.terminate() }
        }
    }

    private func master(_ profile: RemoteServerProfile) async throws -> Master {
        let host = try allowed(profile)
        if let existing = masters[host.id], existing.process.isRunning {
            try host.verify(fingerprint:existing.pin)
            return existing
        }
        if let task = connecting[host.id] { return try await task.value }
        let task = Task { @MainActor () throws -> Master in
            let base = RemoteHostStore.root.appendingPathComponent("sockets",isDirectory:true)
            let fm = FileManager.default
            try fm.createDirectory(at:base,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:base.path)
            let path = base.appendingPathComponent(String(UUID().uuidString.prefix(16))).path
            guard path.utf8.count < 101 else { throw RemoteFailure.service("SSH 控制路径过长。") }
            let log = path + ".log"
            let known = base.appendingPathComponent(host.id + ".known_hosts").path
            guard fm.createFile(atPath:log,contents:nil,attributes:[.posixPermissions:0o600]) else { throw CocoaError(.fileWriteUnknown) }
            defer { try? fm.removeItem(atPath:log) }
            var args = ["-M","-N","-T","-v","-E",log,"-S",path,"-p",String(host.port),
                        "-o","HostName=" + host.hostname, "-o","BatchMode=yes","-o","ConnectTimeout=30",
                        "-o","ServerAliveInterval=15","-o","ServerAliveCountMax=3","-o","ForwardAgent=no",
                        "-o","ForwardX11=no","-o","ClearAllForwardings=yes","-o","PermitLocalCommand=no",
                        "-o","ControlPersist=no","-o","UpdateHostKeys=no","-o","FingerprintHash=sha256",
                        "-o","UserKnownHostsFile=\"" + known + "\" ~/.ssh/known_hosts",
                        "-o","StrictHostKeyChecking=" + (host.hostKeyFingerprint == nil ? "accept-new" : "yes")]
            if !host.username.isEmpty { args += ["-l",host.username] }
            if !host.identityFile.isEmpty { args += ["-i",(host.identityFile as NSString).expandingTildeInPath] }
            if !host.proxyJump.isEmpty { args += ["-J",host.proxyJump] }
            let process = Self.process(Self.ssh,args + ["--",host.destination])
            process.standardOutput = FileHandle.nullDevice
            try process.run()
            var retain = false
            defer { if !retain && process.isRunning { process.terminate() } }
            for _ in 0..<Int(SshReconnectLadder.connectTimeoutSeconds * 10) {
                try Task.checkCancellation()
                if !process.isRunning || fm.fileExists(atPath:path) {
                    let result = (try? String(contentsOfFile:log,encoding:.utf8)) ?? ""
                    if result.contains("REMOTE HOST IDENTIFICATION HAS CHANGED") || result.contains("Host key verification failed") {
                        throw RemoteFailure.untrusted("SSH 主机密钥校验失败，已暂停连接。")
                    }
                    if !process.isRunning, SshReconnectLadder.classifyError(result) == .authRequired {
                        throw RemoteFailure.disconnected("SSH Authentication failed，请检查用户名、密钥或跳板机权限。")
                    }
                    guard process.isRunning, let pin = SSHHostKeyLog.fingerprint(in:result) else {
                        throw RemoteFailure.disconnected("SSH 验证失败，请检查账号、密钥、跳板及已知主机。")
                    }
                    try self.allowed(host).verify(fingerprint:pin)
                    retain = true
                    return Master(path,pin,process)
                }
                try await Task.sleep(for:.milliseconds(100))
            }
            throw RemoteFailure.disconnected("SSH 连接超时。")
        }
        connecting[host.id] = task
        defer { if connecting[host.id] == task { connecting[host.id] = nil } }
        let result = try await task.value
        guard connecting[host.id] == task else { throw CancellationError() }
        masters[host.id] = result
        result.process.terminationHandler = { [weak self, weak result] _ in
            Task { @MainActor in
                guard let self, let result, self.masters[host.id] === result else { return }
                guard self.opening[host.id] == nil, !self.waking.contains(host.id) else { return }
                self.record(host,RemoteFailure.disconnected("SSH 已断开。"))
            }
        }
        return result
    }

    func probe(_ profile:RemoteServerProfile) async throws -> String {
        if profile.hostKeyFingerprint != nil { return try await master(profile).pin }
        let host = try prepareTest(profile)
        do {
            let pin = try await master(host).pin
            slowTimers.removeValue(forKey:host.id)?.cancel()
            if host.hostKeyFingerprint == nil { store.setRuntimeState(host.id,.init()) }
            return pin
        } catch { record(host,error); throw error }
    }

    private func multiplex(_ master:Master, _ arguments:[String], _ host:RemoteServerProfile) async throws -> Data {
        guard master.process.isRunning else { throw RemoteFailure.disconnected("SSH 已断开。") }
        return try await run(Self.ssh, Self.muxOnly + ["-S",master.socket] + arguments + ["--",host.destination])
    }

    private func descriptor(_ host:RemoteServerProfile, _ master:Master, deploy:Bool, deferIfBusy:Bool = true) async throws -> Object {
        let data: Data
        if deploy {
            guard let script = Bundle.main.resourceURL?.appendingPathComponent("JarvisRemote/deploy.py"),
                  FileManager.default.fileExists(atPath:script.path) else { throw RemoteFailure.service("缺少 JarvisRemote/deploy.py") }
            let python = ConnectorRuntime.resources.appendingPathComponent("python/bin/python3.12").path
            // Use deploy.py's own manifest, transactional installer and preflight,
            // but only through the master whose negotiated key we just pinned.
            let bootstrap = """
            import runpy,sys,json,inspect
            deploy=runpy.run_path(sys.argv[1])['deploy']
            original=deploy.__globals__['ssh_command']
            def through_master(host,**kwargs):
                command=original(host)[-1]
                return ['/usr/bin/ssh','-F','/dev/null','-o','ProxyCommand=/usr/bin/false','-T','-S',sys.argv[2],'--',host,command]
            deploy.__globals__['ssh_command']=through_master
            options = dict(pinned_host_id=sys.argv[4] or None)
            if 'defer_if_busy' in inspect.signature(deploy).parameters:
                options['defer_if_busy'] = sys.argv[5] == '1'
            try:
                print(json.dumps(deploy(sys.argv[3], **options)))
            except Exception as error:
                print(json.dumps(dict(error=str(error))))
            """
            data = try await run(FileManager.default.isExecutableFile(atPath:python) ? python : "/usr/bin/python3",
                                 ["-I","-B","-c",bootstrap,script.path,master.socket,host.destination,host.runtimeHostID ?? "",
                                  deferIfBusy ? "1" : "0"],timeout:SshReconnectLadder.deployTimeoutSeconds)
        } else {
            data = try await run(Self.ssh,Self.muxOnly + ["-T","-S",master.socket,"--",host.destination,
                                                          "cat \"$HOME/.jarvis-remote/state/daemon.json\""])
        }
        guard let row = WorkBridge.dict(data) else { throw RemoteFailure.untrusted("服务描述无效。") }
        if let reason = row["error"] as? String {
            switch SshReconnectLadder.classifyError(reason) {
            case .serverReplaced: throw RemoteFailure.untrusted("服务身份已更换，请核实后重新添加服务器。")
            case .hostKeyChanged: throw RemoteFailure.untrusted("SSH 主机指纹已改变。")
            case .authRequired: throw RemoteFailure.disconnected("远端拒绝了配对凭据，请检查登录权限。")
            default: throw RemoteFailure.disconnected("远端服务启动失败，请检查网络和远端 Python 环境。")
            }
        }
        return row
    }
    private static func freePort() throws -> Int {
        let fd = Darwin.socket(AF_INET,SOCK_STREAM,0)
        guard fd >= 0 else { throw RemoteFailure.service("无法分配端口。") }
        defer { Darwin.close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET); address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to:&address) { ptr in
            ptr.withMemoryRebound(to:sockaddr.self,capacity:1) {
                Darwin.bind(fd,$0,length) == 0 && getsockname(fd,$0,&length) == 0
            }
        }
        guard ok else { throw RemoteFailure.service("无法绑定回环端口。") }
        return Int(UInt16(bigEndian:address.sin_port))
    }

    private func establish(_ host:RemoteServerProfile, master:Master, deploy:Bool, deferIfBusy:Bool) async throws -> Tunnel {
        let row = try await descriptor(host,master,deploy:deploy,deferIfBusy:deferIfBusy)
        try Task.checkCancellation()
        guard let remote = row["port"] as? Int, (1...65535).contains(remote),
              let token = row["auth_token"] as? String, token.count >= 24,
              let instance = row["server_instance_id"] as? String, !instance.isEmpty,
              let identity = row["host_id"] as? String, !identity.isEmpty,
              host.runtimeHostID == nil || host.runtimeHostID == identity else { throw RemoteFailure.untrusted("服务身份记录不匹配。") }
        if !(deploy && row["status"] as? String == "activated" && host.runtimeHostID == identity) {
            try host.verify(fingerprint:master.pin,instance:instance)
        }
        let existing = tunnels[host.id]
        let reuse = existing?.master === master && existing?.instance == instance &&
            existing?.token == token && existing?.remotePort == remote
        let port: Int
        if reuse, let existing { port = existing.port }
        else {
            port = try Self.freePort()
            _ = try await multiplex(master,["-O","forward","-L",Self.forward(port,remote)],host)
        }
        var tunnel = Tunnel(port:port,token:token,master:master,instance:instance,remotePort:remote,
                            deferred:deploy ? row["status"] as? String == "deferred" : store.runtimeState(host.id).deferredUpgrade)
        do {
            let actual = try await httpCall(tunnel,"identity",timeout:10)
            guard actual["server_instance_id"] as? String == instance, actual["host_id"] as? String == identity,
                  let pid = actual["pid"] as? Int, pid == row["pid"] as? Int,
                  actual["version"] as? String == row["version"] as? String else { throw RemoteFailure.untrusted("隧道对端与服务身份不匹配。") }
            tunnel.capabilities = Set(actual["capabilities"] as? [String] ?? [])
            for bridge in Array(bridges.values) where bridge.server == host.id && bridge.work != nil &&
                bridge.socket != master.socket && bridge.localPort > 0 && bridge.remotePort > 0 {
                try await bind(bridge,to:tunnel,host:host)
            }
            try Task.checkCancellation()
            var current = try allowed(host)
            current.runtimeHostID = identity; current.serverInstanceID = instance
            current.daemonVersion = actual["version"] as? String; current.daemonPort = remote
            current.contact = .live; current.lastVerifiedAt = Date()
            guard store.save(current) else { throw RemoteFailure.service("无法保存服务器身份。") }
            if !reuse, let old = existing, old.master === master {
                Task { _ = try? await multiplex(master,["-O","cancel","-L",Self.forward(old.port,old.remotePort)],host) }
            }
            return tunnel
        } catch {
            if !reuse { _ = try? await multiplex(master,["-O","cancel","-L",Self.forward(port,remote)],host) }
            throw error
        }
    }

    private static func forward(_ from:Int, _ to:Int) -> String { "127.0.0.1:\(from):127.0.0.1:\(to)" }

    private func open(_ profile:RemoteServerProfile, deploy:Bool = false, deferIfBusy:Bool = true, revalidate:Bool = false) async throws -> Tunnel {
        let host = try allowed(profile)
        let id = host.id
        guard host.hostKeyFingerprint != nil else {
            throw RemoteFailure.service("请先在「设置 → 远程服务器」中点击测试连接以确认主机指纹。")
        }
        if let task = opening[id] { return try await task.value }
        let cached = tunnels[id].flatMap { $0.master.process.isRunning && !deploy && $0.instance == host.serverInstanceID ? $0 : nil }
        if let cached, !revalidate { return cached }
        if idleRetries.contains(id) {
            // A new foreground request should not sit behind a five-minute idle timer.
            retries.removeValue(forKey:id)?.cancel()
            idleRetries.remove(id)
        }
        let state = store.runtimeState(id)
        if retries[id] != nil { throw RemoteFailure.disconnected("网络波动，正在自动重连。") }
        if state.phase == .failed || !SshReconnectLadder.isRetryable(state.phase) {
            throw RemoteFailure.service(state.message)
        }
        if cached == nil { begin(id,retry:state.phase == .reconnecting) }
        let task = Task { @MainActor () throws -> Tunnel in
            if let cached {
                do {
                    try await self.checkHealth(cached,host:host)
                    try Task.checkCancellation()
                    return cached
                } catch RemoteFailure.disconnected {
                    try Task.checkCancellation()
                    if self.waking.contains(id) { throw RemoteFailure.disconnected("正在确认唤醒后的连接。") }
                    self.begin(id)
                }
            }
            let master = try await self.master(host)
            try Task.checkCancellation()
            try host.verify(fingerprint:master.pin)
            let value: Tunnel
            if cached == nil && !deploy && host.serverInstanceID != nil {
                do {
                    value = try await self.establish(host,master:master,deploy:false,deferIfBusy:deferIfBusy)
                } catch RemoteFailure.disconnected where master.process.isRunning {
                    // Missing daemon.json or a stopped daemon. The installer checks the
                    // pinned identity and never replaces an unverifiable incumbent.
                    try Task.checkCancellation()
                    value = try await self.establish(host,master:master,deploy:true,deferIfBusy:deferIfBusy)
                }
            } else {
                value = try await self.establish(host,master:master,deploy:true,deferIfBusy:deferIfBusy)
            }
            try Task.checkCancellation()
            guard master.process.isRunning else { throw RemoteFailure.disconnected("SSH 已断开。") }
            self.tunnels[id] = value
            if self.testing[id] == nil {
                self.connected(id,tunnel:value)
            } else {
                var pending = self.store.runtimeState(id)
                pending.capabilities = value.capabilities
                pending.deferredUpgrade = value.deferred
                self.store.setRuntimeState(id,pending)
            }
            return value
        }
        opening[id] = task
        defer { if opening[id] == task { opening[id] = nil } }
        do { return try await task.value }
        catch {
            if opening[id] == task {
                opening[id] = nil
                if case RemoteFailure.disconnected = error, cached != nil, waking.contains(id) { throw error }
                record(host,error)
            }
            throw error
        }
    }

    func ensureReady(_ profile: RemoteServerProfile) async throws -> RemoteServerProfile {
        let host = try allowed(profile)
        guard host.hostKeyFingerprint != nil else {
            throw RemoteFailure.service("请先在「设置 → 远程服务器」中点击测试连接以确认主机指纹。")
        }
        _ = try await open(host,deploy:host.serverInstanceID == nil,deferIfBusy:true,revalidate:true)
        try Task.checkCancellation()
        let current = try allowed(host)
        if current.detectedAgents.isEmpty {
            Task(priority:.background) { try? await self.doctor(current) }
        }
        return current
    }

    func confirmSSH(_ profile: RemoteServerProfile, confirmed: String?) async throws {
        let actual = try await master(profile).pin
        try Task.checkCancellation()
        var host = try allowed(profile)
        try host.verify(fingerprint:actual)
        if host.hostKeyFingerprint == nil {
            guard confirmed == actual else { throw RemoteFailure.service("请先核对 SSH 指纹。") }
            host.hostKeyFingerprint = actual
            guard store.save(host) else { throw RemoteFailure.service("无法保存主机指纹。") }
        }
    }

    func testConnection(_ profile: RemoteServerProfile, confirmed: String? = nil) async throws {
        let id = profile.id
        if let task = testing[id] { return try await task.value }
        let host = try prepareTest(profile)
        monitors.removeValue(forKey:id)?.cancel()
        waking.remove(id)
        let task = Task { @MainActor in
            try await self.confirmSSH(host,confirmed:confirmed)
            let tunnel = try await self.open(host,deploy:true,deferIfBusy:true)
            try Task.checkCancellation()
            try await self.doctor(host)
            try Task.checkCancellation()
            guard self.tunnels[id]?.master === tunnel.master, self.tunnels[id]?.port == tunnel.port else {
                throw RemoteFailure.disconnected("SSH 已断开。")
            }
            self.connected(id,tunnel:tunnel)
        }
        testing[id] = task
        defer { if testing[id] == task { testing[id] = nil } }
        do { try await task.value }
        catch {
            let phase = store.runtimeState(id).phase
            if testing[id] == task && (phase == .connecting || phase == .connected) { record(host,error) }
            throw error
        }
    }

    // Explicit retry still checks the original SSH and service pins.
    private func prepareTest(_ profile:RemoteServerProfile) throws -> RemoteServerProfile {
        if var saved = store.profile(profile.id), saved.connectionKey == profile.connectionKey,
           saved.sshEnabled, saved.contact == .refused {
            saved.contact = .offline
            guard store.save(saved) else { throw RemoteFailure.service("无法保存服务器状态。") }
        }
        let host = try allowed(profile)
        retries.removeValue(forKey:host.id)?.cancel()
        idleRetries.remove(host.id)
        begin(host.id)
        return host
    }

    func testAndDeploy(_ profile: RemoteServerProfile, confirmed: String? = nil) async throws {
        try await testConnection(profile,confirmed:confirmed)
    }

    private func request(_ tunnel:Tunnel, _ path:String, _ query:[String:String]) throws -> URLRequest {
        var url = URLComponents()
        url.scheme = "http"; url.host = "127.0.0.1"; url.port = tunnel.port; url.path = "/v1/" + path
        if !query.isEmpty { url.queryItems = query.map { URLQueryItem(name:$0.key,value:$0.value) } }
        guard let endpoint = url.url, tunnel.master.process.isRunning else { throw RemoteFailure.disconnected("SSH 已断开。") }
        var request = URLRequest(url:endpoint)
        request.setValue("Bearer " + tunnel.token,forHTTPHeaderField:"Authorization")
        return request
    }

    private func httpCall(_ tunnel:Tunnel, _ path:String, _ body:Object? = nil, _ query:[String:String] = [:],
                          timeout:TimeInterval = 40) async throws -> Object {
        var request = try request(tunnel,path,query)
        request.timeoutInterval = timeout
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json",forHTTPHeaderField:"Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject:body)
        }
        if path == "agent/install" { request.timeoutInterval = 600 }
        let (data,response): (Data,URLResponse)
        do { (data,response) = try await http.data(for:request) }
        catch { try Task.checkCancellation(); throw RemoteFailure.disconnected("远端暂时无法确认。") }
        guard let reply = response as? HTTPURLResponse, data.count <= 32_000_000 else { throw RemoteFailure.disconnected("服务响应无效。") }
        if reply.statusCode == 401 { throw RemoteFailure.untrusted("服务拒绝了配对凭据。") }
        if path == "agent/install", reply.statusCode == 200 {
            let lines = String(decoding:data,as:UTF8.self).split(separator:"\n").filter{$0.hasPrefix("data: ")}
            guard let line = lines.last, let row = WorkBridge.dict(Data(line.dropFirst(6).utf8)), row["exit_code"] as? Int == 0 else {
                throw RemoteFailure.service("远端安装未成功，请检查安装源与权限。")
            }
            return row
        }
        guard let row = WorkBridge.dict(data) else { throw RemoteFailure.disconnected("服务响应无效。") }
        guard reply.statusCode == 200 else { throw RemoteFailure.service(row["error"] as? String ?? "远端请求被拒绝。") }
        return row
    }
    private func call(_ profile:RemoteServerProfile, _ path:String, _ body:Object? = nil, _ query:[String:String] = [:],
                      timeout:TimeInterval = 40, expectedInstance:String? = nil) async throws -> Object {
        let host = try allowed(profile)
        if path.hasPrefix("agent/") && path != "agent/install" && !host.allowWorkChat ||
            path.hasPrefix("pty/") && !host.allowWorkTerminal ||
            path.hasPrefix("fs/") && !host.allowWorkChat && !host.allowWorkTerminal ||
            body?["peer"] != nil && !host.allowCollaboration {
            throw RemoteFailure.service("未授权此远端功能。")
        }
        let tunnel = try await open(host)
        try Task.checkCancellation()
        if let expectedInstance, expectedInstance != tunnel.instance { throw RemoteFailure.service("服务实例已更换，已停止读取。") }
        do {
            guard try allowed(host).serverInstanceID == tunnel.instance else { throw RemoteFailure.untrusted("服务实例已更换。") }
            let result = try await httpCall(tunnel,path,body,query,timeout:timeout)
            try Task.checkCancellation()
            guard try allowed(host).serverInstanceID == tunnel.instance else { throw RemoteFailure.service("服务实例已更换。") }
            return result
        } catch { record(host,error,tunnel:tunnel); throw error }
    }

    func doctor(_ profile:RemoteServerProfile) async throws {
        let id = profile.id
        if let task = doctors[id] { return try await task.value }
        let task = Task { try await self.refreshDoctor(profile) }
        doctors[id] = task
        defer { if doctors[id] == task { doctors[id] = nil } }
        try await task.value
    }
    private func refreshDoctor(_ profile:RemoteServerProfile) async throws {
        let row = try await call(profile,"doctor")
        guard let agents = row["agents"] as? [String:Object] else { throw RemoteFailure.service("无 Agent 检查结果。") }
        var host = try allowed(profile)
        for provider in WorkAgent.allCases {
            let item = agents[provider.command] ?? [:]
            host.detectedAgents[provider] = RemoteAgentStatus(installed:item["path"] is String,version:item["version"] as? String,
                login:item["login"] as? String,path:item["path"] as? String)
        }
        host.resolvedCodexHome = row["codex_home"] as? String
        store.save(host)
    }
    static func installPlan(_ agent:WorkAgent) -> [String] {
        switch agent {
        case .codex: return ["npm","install","-g","@openai/codex"]
        case .dsh: return []
        case .claude: return ["npm","install","-g","@anthropic-ai/claude-code"]
        case .antigravity: return ["/bin/bash","-o","pipefail","-c","curl -fsSL https://antigravity.google/cli/install.sh | /bin/bash"]
        }
    }
    func installAgent(_ profile:RemoteServerProfile,agent:WorkAgent) async throws {
        guard agent != .dsh else {throw RemoteFailure.service("DSH 目前仅支持本机。")}
        _ = try await call(profile,"agent/install",["agent":agent.command,"confirmed":true,"plan":Self.installPlan(agent)])
        try await doctor(profile)
    }
    func listDirectory(_ profile:RemoteServerProfile,path:String) async throws -> RemoteDirectory {
        guard RemoteServerProfile.validPath(path) else { throw RemoteFailure.service("请输入绝对路径或 ~。") }
        let row = try await call(profile,"fs/list",["path":path])
        guard let path = row["path"] as? String, path.hasPrefix("/"), let entries = row["entries"] as? [Object] else {
            throw RemoteFailure.service("目录不可用。")
        }
        return RemoteDirectory(path:path,children:entries.filter{ $0["kind"] as? String == "directory" }.compactMap{ $0["name"] as? String },
                               branch:row["branch"] as? String)
    }
    func models(_ host:RemoteServerProfile,agent:WorkAgent,cwd:String) async throws -> [WorkModel] {
        guard agent != .dsh, host.allowWorkChat, RemoteServerProfile.validPath(cwd) else { throw WorkIssue.authorization }
        let tunnel = try await open(host)
        guard tunnel.capabilities.contains("agent.models.v1") else { throw WorkCatalogFailure.unsupported }
        let row = try await call(host,"agent/models",["agent":agent.command,"cwd":cwd],
                                 timeout:18,expectedInstance:tunnel.instance)
        return try Self.decodeModels(row,agent:agent)
    }
    static func decodeModels(_ row:Object,agent:WorkAgent) throws -> [WorkModel] {
        guard row["agent"] as? String == agent.command else { throw WorkIssue.failed }
        switch agent {
        case .claude:
            return WorkModel.claudeModels(picker:row["picker"] as? Object ?? [:],
                ids:row["ids"] as? [String] ?? [],aliases:row["aliases"] as? [String:String] ?? [:])
        case .codex:
            var seen=Set<String>()
            let entries = (row["models"] as? [Object] ?? []).prefix(500).compactMap(WorkModel.codex)
                .filter { seen.insert($0.id).inserted }
            guard !entries.isEmpty else { throw WorkIssue.noAnswer }
            return [WorkModel(id:"",name:"CLI")] + entries
        case .antigravity:
            return try WorkModel.agyModels(row["models"] as? String ?? "")
        case .dsh: throw WorkIssue.authorization
        }
    }
    func launch(_ host:RemoteServerProfile,agent:WorkAgent,cwd:String,operationID:String,peer:[String:String]?,
                selection:WorkOptions? = nil) async throws -> Object {
        guard agent != .dsh else {throw RemoteFailure.service("DSH 目前仅支持本机。")}
        var body:Object = ["agent":agent.command,"cwd":cwd,"operation_id":operationID]
        if let peer { body["peer"] = peer }
        if agent == .claude, let selection, !selection.model.isEmpty || !selection.effort.isEmpty {
            let tunnel = try await open(host)
            guard tunnel.capabilities.contains("agent.models.v1") else {
                throw RemoteFailure.service(JarvisLanguage.text("远端版本不支持选择 Claude 模型，请先更新或选择远端默认模型。",
                    "Update the remote service or use the default Claude model."))
            }
            if !selection.model.isEmpty { body["model"] = selection.model }
            if !selection.effort.isEmpty { body["effort"] = selection.effort }
            return try await call(host,"agent/launch",body,expectedInstance:tunnel.instance)
        }
        return try await call(host,"agent/launch",body)
    }
    func send(_ host:RemoteServerProfile,session:String,message:Object) async throws {
        let result = try await call(host,"agent/send",["session_id":session,"message":message])
        guard result["queued"] as? Bool == true else { throw RemoteFailure.disconnected("消息回执暂时无法确认。") }
    }
    func events(_ host:RemoteServerProfile,session:String,afterSeq:Int) async throws -> Object {
        try await call(host,"agent/events",nil,["session_id":session,"after_seq":String(afterSeq)])
    }
    func eventsPage(_ host: RemoteServerProfile, session: String, direction: String, afterSeq: Int? = nil,
                    beforeSeq: Int? = nil, limit: Int? = nil, budgetBytes: Int? = nil) async throws -> Object {
        var query = ["session_id":session, "direction":direction]
        if let afterSeq { query["after_seq"] = String(afterSeq) }
        if let beforeSeq { query["before_seq"] = String(beforeSeq) }
        if let limit { query["limit"] = String(limit) }
        if let budgetBytes { query["budget_bytes"] = String(budgetBytes) }
        return try await call(host,"agent/events",nil,query)
    }

    func fullEvent(_ host: RemoteServerProfile, session: String, seq: Int) async throws -> Object {
        try await call(host,"agent/event",nil,["session_id":session,"seq":String(seq)])
    }

    func streamAgentEvents(_ host: RemoteServerProfile, session: String, afterSeq: Int) -> AsyncThrowingStream<Object, Error> {
        stream(host,path:"agent/events",query:["stream":"1","session_id":session,"after_seq":String(afterSeq)])
    }

    func streamPtyOutput(_ host: RemoteServerProfile, session: String, offset: Int) -> AsyncThrowingStream<Object, Error> {
        stream(host,path:"pty/output",query:["stream":"1","session_id":session,"offset":String(offset)])
    }

    private func stream(_ profile:RemoteServerProfile, path:String, query:[String:String]) -> AsyncThrowingStream<Object, Error> {
        AsyncThrowingStream { continuation in
            let reader = Task { @MainActor in
                var source: Tunnel?
                do {
                    let host = try self.allowed(profile)
                    guard path == "agent/events" ? host.allowWorkChat : host.allowWorkTerminal else {
                        throw RemoteFailure.service("未授权此远端功能。")
                    }
                    let tunnel = try await self.open(host)
                    try Task.checkCancellation()
                    source = tunnel
                    var request = try self.request(tunnel,path,query)
                    request.setValue("text/event-stream",forHTTPHeaderField:"Accept")
                    let (bytes,response) = try await self.http.bytes(for:request)
                    defer { bytes.task.cancel() }
                    guard let reply = response as? HTTPURLResponse else { throw RemoteFailure.disconnected("服务响应无效。") }
                    if reply.statusCode == 401 { throw RemoteFailure.untrusted("服务拒绝了配对凭据。") }
                    guard reply.statusCode == 200, reply.mimeType == "text/event-stream" else {
                        throw RemoteFailure.service("远端事件流不可用。")
                    }
                    var ended = false
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        guard line.hasPrefix("data: ") else { continue }
                        guard self.tunnels[host.id]?.master === tunnel.master, self.tunnels[host.id]?.port == tunnel.port,
                              try self.allowed(host).serverInstanceID == tunnel.instance else { throw CancellationError() }
                        guard let row = WorkBridge.dict(Data(line.dropFirst(6).utf8)) else {
                            throw RemoteFailure.service("远端事件格式无效。")
                        }
                        ended = row["journal_gap"] as? Bool == true ||
                            (row["verdict"] as? String != "live" && row["has_more"] as? Bool != true)
                        if case .terminated = continuation.yield(row) { return }
                    }
                    try Task.checkCancellation()
                    if !ended { throw RemoteFailure.disconnected("远端事件流已中断。") }
                    continuation.finish()
                } catch {
                    if Task.isCancelled || error is CancellationError {
                        continuation.finish(throwing:CancellationError())
                        return
                    }
                    let failure = (error as? RemoteFailure) ?? RemoteFailure.disconnected("远端事件流已中断。")
                    if let source { self.record(profile,failure,tunnel:source) }
                    continuation.finish(throwing:failure)
                }
            }
            continuation.onTermination = { @Sendable _ in reader.cancel() }
        }
    }

    func fsStat(_ host: RemoteServerProfile, path: String) async throws -> Object {
        try await call(host,"fs/stat",["path":path],timeout:15)
    }

    func fsReadChunk(_ host: RemoteServerProfile, path: String, offset: Int64, length: Int,
                     expectedInstance: String? = nil) async throws -> Object {
        guard offset >= 0, (1...393216).contains(length) else { throw RemoteFailure.service("无效的文件读取范围。") }
        return try await call(host,"fs/read_chunk",["path":path,"offset":offset,"length":length],
                              timeout:20,expectedInstance:expectedInstance)
    }

    func fsUploadChunk(_ host: RemoteServerProfile, session: String, uploadID: String, filename: String,
                       offset: Int64, data: Data, final: Bool) async throws -> Object {
        guard offset >= 0, data.count <= 393216 else { throw RemoteFailure.service("无效的文件上传范围。") }
        return try await call(host,"fs/upload_chunk",["session_id":session,"upload_id":uploadID,
            "filename":filename,"offset":offset,"data_b64":data.base64EncodedString(),"final":final],timeout:20)
    }

    func list(_ host:RemoteServerProfile,pty:Bool = false) async throws -> [Object] {
        try await call(host,pty ? "pty/list":"agent/list")["sessions"] as? [Object] ?? []
    }
    func stop(_ host:RemoteServerProfile,session:String,pty:Bool = false) async throws -> Object {
        try await call(host,pty ? "pty/stop":"agent/stop",["session_id":session])
    }
    func start(_ host:RemoteServerProfile,cwd:String,operationID:String,cols:Int,rows:Int) async throws -> Object {
        try await call(host,"pty/start",["cwd":cwd,"operation_id":operationID,"cols":cols,"rows":rows])
    }
    func input(_ host:RemoteServerProfile,session:String,bytes:Data) async throws {
        let row = try await call(host,"pty/input",["session_id":session,"data":bytes.base64EncodedString()])
        guard row["queued"] as? Bool == true else { throw RemoteFailure.disconnected("终端输入暂时无法确认。") }
    }
    func resize(_ host:RemoteServerProfile,session:String,cols:Int,rows:Int) async throws {
        let row = try await call(host,"pty/resize",["session_id":session,"cols":cols,"rows":rows])
        guard row["queued"] as? Bool == true else { throw RemoteFailure.disconnected("终端大小暂时无法确认。") }
    }
    func output(_ host:RemoteServerProfile,session:String,afterOffset:Int) async throws -> Object {
        try await call(host,"pty/output",nil,["session_id":session,"offset":String(afterOffset)])
    }
    func fallback(_ profile:RemoteServerProfile,path:String) async throws -> [String] {
        let host = try allowed(profile)
        guard host.allowWorkTerminal, host.serverInstanceID == nil, host.hostKeyFingerprint != nil,
              RemoteServerProfile.validPath(path) else { throw RemoteFailure.service("请先验证 SSH 主机。") }
        let verified = try await master(host)
        let relative = path == "~" ? "" : path.hasPrefix("~/") ? String(path.dropFirst(2)) : path
        let quoted = "'" + relative.replacingOccurrences(of:"'",with:"'\\''") + "'"
        let dir = path.hasPrefix("/") ? quoted : "\"$HOME\"/" + quoted
        return Self.muxOnly + ["-tt","-S",verified.socket,"--",host.destination,"cd " + dir + " && exec \"$SHELL\" -i"]
    }


    func attachPeer(_ work: WorkSession, host: RemoteServerProfile) async throws -> [String:String]? {
        guard work.toolsEnabled, let group = work.peerGroup?.runtimeID else { return nil }
        guard try allowed(host).allowCollaboration, work.canCollaborate, !work.boardSyncIssue else {
            throw RemoteFailure.service("协作权限已关闭或公告板未能同步。")
        }
        let tunnel = try await open(host)
        let bridge: RemoteMemberBridge
        if let saved = bridges[work.address], saved.group == group, saved.work === work { bridge = saved }
        else {
            closePeer(work.address)
            bridge = try RemoteMemberBridge(work:work,group:group)
            bridges[work.address] = bridge
            try await bridge.start()
        }
        try await bind(bridge,to:tunnel,host:host)
        return ["bridge_url":"http://127.0.0.1:\(bridge.remotePort)/peer", "token":bridge.token,
                "group_id":group, "jarvis_session_id":work.node.actorID]
    }

    private func bind(_ bridge:RemoteMemberBridge, to tunnel:Tunnel, host:RemoteServerProfile) async throws {
        if bridge.socket != tunnel.master.socket {
            let request = "127.0.0.1:\(bridge.remotePort):127.0.0.1:\(bridge.localPort)"
            let receipt = try await multiplex(tunnel.master,["-O","forward","-R",request],host)
            if bridge.remotePort == 0 {
                guard let port = Int(String(decoding:receipt,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)),
                      (1...65535).contains(port) else { throw RemoteFailure.service("无法建立协作反向隧道。") }
                bridge.remotePort = port
            }
            guard let work = bridge.work, bridges[work.address] === bridge else {
                _ = try? await multiplex(tunnel.master,["-O","cancel","-R",Self.forward(bridge.remotePort,bridge.localPort)],host)
                return
            }
            bridge.socket = tunnel.master.socket
        }
    }

    func closePeer(_ id:UUID) {
        guard let bridge = bridges.removeValue(forKey:id) else { return }
        bridge.listener.cancel()
        guard let host = store.profile(bridge.server), let master = masters[host.id], master.socket == bridge.socket else { return }
        let request = "127.0.0.1:\(bridge.remotePort):127.0.0.1:\(bridge.localPort)"
        Task { _ = try? await multiplex(master,["-O","cancel","-R",request],host) }
    }
}

// An untrusted remote process receives one bearer token for one exact group
// and member. No Home action, arbitrary runtime operation or file route exists.
@MainActor private final class RemoteMemberBridge {
    weak var work: WorkSession?
    let group:String, actor:String, server:String
    let token = UUID().uuidString + UUID().uuidString
    let listener: NWListener
    var socket = ""
    var remotePort = 0
    var localPort: Int { Int(listener.port?.rawValue ?? 0) }
    init(work:WorkSession,group:String) throws {
        guard let server = work.remoteServerID else { throw WorkIssue.authorization }
        self.work = work; self.group = group; actor = work.node.actorID; self.server = server
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host:"127.0.0.1",port:.any)
        listener = try NWListener(using:params)
    }
    func start() async throws {
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in
                guard let self else { connection.cancel(); return }
                connection.start(queue:.main)
                self.read(connection,Data())
                DispatchQueue.main.asyncAfter(deadline:.now()+45) { connection.cancel() }
            }
        }
        listener.start(queue:.main)
        for _ in 0..<100 {
            if localPort > 0 { return }
            try await Task.sleep(for:.milliseconds(20))
        }
        listener.cancel()
        throw RemoteFailure.service("无法打开本机协作端口。")
    }
    private func read(_ connection:NWConnection,_ prior:Data) {
        connection.receive(minimumIncompleteLength:1,maximumLength:65536) { [weak self] bytes,_,done,error in
            Task { @MainActor in
                guard let self, let bytes, !bytes.isEmpty, error == nil, prior.count + bytes.count <= 1_060_000 else { connection.cancel(); return }
                let data = prior + bytes
                guard let end = data.range(of:Data("\r\n\r\n".utf8)) else {
                    if data.count > 8192 || done { connection.cancel() } else { self.read(connection,data) }
                    return
                }
                let lines = String(decoding:data[..<end.lowerBound],as:UTF8.self).components(separatedBy:"\r\n")
                let lengths = lines.filter { $0.lowercased().hasPrefix("content-length:") }
                guard lines.first == "POST /peer HTTP/1.1", lengths.count == 1,
                      lines.contains("Authorization: Bearer " + self.token),
                      lines.filter({$0.lowercased().hasPrefix("authorization:")}).count == 1,
                      !lines.contains(where:{ $0.lowercased().hasPrefix("origin:") || $0.lowercased().hasPrefix("transfer-encoding:") }),
                      let size = Int(lengths[0].dropFirst(15).trimmingCharacters(in:.whitespaces)), (1...1_048_576).contains(size)
                else { connection.cancel(); return }
                let body = Data(data[end.upperBound...])
                if body.count < size && !done { self.read(connection,data); return }
                guard body.count == size, let packet = WorkBridge.dict(body), let result = await self.handle(packet) else { connection.cancel(); return }
                let header = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\nContent-Length: \(result.count)\r\n\r\n"
                connection.send(content:Data(header.utf8) + result,completion:.contentProcessed { _ in connection.cancel() })
            }
        }
    }
    private func handle(_ packet:JarvisNode.Object) async -> Data? {
        guard let work, work.node.actorID == actor, work.remoteServerID == server, work.peerGroup?.runtimeID == group,
              work.active, work.toolsEnabled, work.canCollaborate, !work.boardSyncIssue,
              packet["group_id"] as? String == group, packet["jarvis_session_id"] as? String == actor,
              let tool = packet["tool"] as? String, let args = packet["arguments"] as? [String:String],
              Set(args.keys).isSubset(of:["action","target","message","request"]) else { return nil }
        let action = tool == "jarvis_team" ? args["action"] ?? "" : tool
        guard tool == "jarvis_team" ? ["list","send","wait","check"].contains(action) :
                ["doc_list","doc_read","doc_update","doc_ack"].contains(tool) else { return nil }
        let ticket = work.runID
        let response = await work.peer(action == "check" ? "wait" : action,args["target"] ?? "",args["message"] ?? "",args["request"] ?? "")
        guard work.active, work.runID == ticket, work.canCollaborate, work.peerGroup?.runtimeID == group else { return nil }
        if WorkBridge.dict(Data(response.utf8)) != nil { return Data(response.utf8) }
        return try? JSONSerialization.data(withJSONObject:["result":response])
    }
}
