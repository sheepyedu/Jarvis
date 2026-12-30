import Foundation
import Darwin
import AppKit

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

    private func connected(_ id:String, tunnel:Tunnel) {
        retries.removeValue(forKey:id)?.cancel()
        idleRetries.remove(id)
        slowTimers.removeValue(forKey:id)?.cancel()
        var state = store.runtimeState(id)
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
        idleRetries.insert(id)
        let delay = SshReconnectLadder.delay(attempt:state.attempt,idle:true)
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
                    waking.remove(id)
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
        let (data,response): (Data,URLResponse)
        do { (data,response) = try await http.data(for:request) }
        catch { try Task.checkCancellation(); throw RemoteFailure.disconnected("远端暂时无法确认。") }
        guard let reply = response as? HTTPURLResponse, data.count <= 32_000_000 else { throw RemoteFailure.disconnected("服务响应无效。") }
        if reply.statusCode == 401 { throw RemoteFailure.untrusted("服务拒绝了配对凭据。") }
        guard let row = WorkBridge.dict(data) else { throw RemoteFailure.disconnected("服务响应无效。") }
        guard reply.statusCode == 200 else { throw RemoteFailure.service(row["error"] as? String ?? "远端请求被拒绝。") }
        return row
    }
    private func call(_ profile:RemoteServerProfile, _ path:String, _ body:Object? = nil, _ query:[String:String] = [:],
                      timeout:TimeInterval = 40, expectedInstance:String? = nil) async throws -> Object {
        let host = try allowed(profile)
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

    func fsStat(_ host: RemoteServerProfile, path: String) async throws -> Object {
        try await call(host,"fs/stat",["path":path],timeout:15)
    }

    func fsReadChunk(_ host: RemoteServerProfile, path: String, offset: Int64, length: Int,
                     expectedInstance: String? = nil) async throws -> Object {
        guard offset >= 0, (1...393216).contains(length) else { throw RemoteFailure.service("无效的文件读取范围。") }
        return try await call(host,"fs/read_chunk",["path":path,"offset":offset,"length":length],
                              timeout:20,expectedInstance:expectedInstance)
    }
}
