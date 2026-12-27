import Foundation
import ImageIO
import AVFoundation
import Network
import Darwin

enum RemoteMediaLimits {
    static let readChunkSize: Int = 384 * 1024
    static let rangeChunkSize: Int = 256 * 1024
    static let maxFullReadBytes: Int64 = 50 * 1024 * 1024
    static let maxImageBytes: Int = 8 * 1024 * 1024
    static let maxImageDimension: Int = 32_768
    static let maxImagePixels: Int = 33_554_432
    static let lruMaxItems: Int = 128
    static let lruMaxBytes: Int = 16 * 1024 * 1024
}

enum RemoteMediaError: Error {
    case invalidPath, invalidReply, notRegular, fileTooLarge, fileChangedDuringRead
    case imageBombRejected, invalidImage, listenerUnavailable, invalidRequest
}

struct RemoteFileStat: Equatable, Sendable {
    let path: String
    let size: Int64
    let mtime: Double
    let ctime: Double
    let isRegular: Bool
    let mime: String
    let kind: String

    func matches(_ other: Self) -> Bool {
        other.isRegular && path == other.path && size == other.size && mtime == other.mtime && ctime == other.ctime
    }

    func validate(_ chunk: RemoteChunkReply, offset: Int64, length: Int) throws {
        guard chunk.size == size, chunk.mtime == mtime, chunk.ctime == ctime,
              chunk.offset == offset, chunk.data.count == length,
              chunk.eof == (offset + Int64(length) == size) else {
            throw RemoteMediaError.fileChangedDuringRead
        }
    }

    static func parse(_ row: [String: Any]) throws -> Self {
        guard let path = row["path"] as? String, let size = row["size"] as? Int64,
              let mtime = row["mtime"] as? Double, let ctime = row["ctime"] as? Double,
              mtime.isFinite, ctime.isFinite, let regular = row["is_regular"] as? Bool,
              let mime = row["mime"] as? String, let kind = row["kind"] as? String else {
            throw RemoteMediaError.invalidReply
        }
        return Self(path:path, size:size, mtime:mtime, ctime:ctime, isRegular:regular, mime:mime, kind:kind)
    }
}

struct RemoteChunkReply: Sendable {
    let data: Data
    let offset: Int64
    let size: Int64
    let mtime: Double
    let ctime: Double
    let eof: Bool

    static func parse(_ row: [String: Any]) throws -> Self {
        guard let offset = row["offset"] as? Int64, let size = row["size"] as? Int64,
              let mtime = row["mtime"] as? Double, let ctime = row["ctime"] as? Double,
              let eof = row["eof"] as? Bool, let encoded = row["data_b64"] as? String,
              encoded.utf8.count <= 512 * 1024, let bytes = Data(base64Encoded:encoded),
              bytes.count == row["length"] as? Int else { throw RemoteMediaError.invalidReply }
        return Self(data:bytes, offset:offset, size:size, mtime:mtime, ctime:ctime, eof:eof)
    }
}

protocol RemoteFSBackend: Sendable {
    func stat(context: ChatRemoteContext, path: String) async throws -> RemoteFileStat
    func readChunk(context: ChatRemoteContext, path: String, offset: Int64, length: Int) async throws -> RemoteChunkReply
}

struct LiveRemoteFSBackend: RemoteFSBackend {
    @MainActor private func host(_ context: ChatRemoteContext) throws -> RemoteServerProfile {
        guard let host = RemoteHostStore.shared.profile(context.serverID),
              host.sshEnabled, host.allowWorkChat, host.contact != .refused, host.contact != .retired,
              !context.serverInstanceID.isEmpty, host.serverInstanceID == context.serverInstanceID else {
            throw RemoteFailure.untrusted("远端服务身份或授权已改变。")
        }
        return host
    }

    @MainActor func stat(context: ChatRemoteContext, path: String) async throws -> RemoteFileStat {
        let row = try await RemoteRuntimeClient.shared.fsStat(host(context), path:path)
        _ = try host(context)
        return try RemoteFileStat.parse(row)
    }

    @MainActor func readChunk(context: ChatRemoteContext, path: String, offset: Int64, length: Int) async throws -> RemoteChunkReply {
        let row = try await RemoteRuntimeClient.shared.fsReadChunk(host(context), path:path, offset:offset,
                                                                   length:length, expectedInstance:context.serverInstanceID)
        _ = try host(context)
        return try RemoteChunkReply.parse(row)
    }
}

struct RemoteFilePreviewReader: Sendable {
    let backend: any RemoteFSBackend
    init(backend: any RemoteFSBackend = LiveRemoteFSBackend()) { self.backend = backend }

    // POSIX paths on the other host. Never expand "~" or resolve symlinks on this Mac.
    static func resolve(context: ChatRemoteContext, path: String) throws -> String {
        guard !path.isEmpty, !path.hasPrefix("//"), !path.hasPrefix("~"),
              !path.contains("\\"), path.rangeOfCharacter(from:.controlCharacters) == nil,
              RemoteServerProfile.validPath(context.workspacePath) else { throw RemoteMediaError.invalidPath }
        let full = path.hasPrefix("/") ? path : context.workspacePath + "/" + path
        let parts = full.split(separator:"/").filter { $0 != "." }
        guard !parts.contains(".."), !parts.isEmpty, full.utf8.count <= 4096 else { throw RemoteMediaError.invalidPath }
        return (full.hasPrefix("/") ? "/" : "") + parts.joined(separator:"/")
    }

    func readAll(context: ChatRemoteContext, path: String,
                 maxBytes: Int64 = RemoteMediaLimits.maxFullReadBytes) async throws -> Data {
        let resolved = try Self.resolve(context:context, path:path)
        let stat = try await backend.stat(context:context, path:resolved)
        return try await read(context:context, resolved:resolved, stat:stat, maxBytes:maxBytes)
    }

    fileprivate func read(context: ChatRemoteContext, resolved: String, stat: RemoteFileStat, maxBytes: Int64) async throws -> Data {
        guard stat.size <= min(maxBytes, RemoteMediaLimits.maxFullReadBytes) else { throw RemoteMediaError.fileTooLarge }
        var data = Data()
        try await stream(context:context, path:resolved, stat:stat) { data.append($0) }
        guard data.count == Int(stat.size) else { throw RemoteMediaError.fileChangedDuringRead }
        return data
    }

    private func stream(context: ChatRemoteContext, path: String, stat: RemoteFileStat,
                        consume: (Data) throws -> Void) async throws {
        guard stat.isRegular, stat.size >= 0 else { throw RemoteMediaError.notRegular }
        var offset: Int64 = 0
        do {
            while offset < stat.size {
                try Task.checkCancellation()
                let length = Int(min(Int64(RemoteMediaLimits.readChunkSize), stat.size - offset))
                let reply = try await backend.readChunk(context:context, path:path, offset:offset, length:length)
                try stat.validate(reply, offset:offset, length:length)
                try consume(reply.data)
                offset += Int64(reply.data.count)
            }
            try Task.checkCancellation()
            let post = try await backend.stat(context:context, path:path)
            guard offset == stat.size, stat.matches(post) else { throw RemoteMediaError.fileChangedDuringRead }
        } catch RemoteFailure.service(let reason) where ["file_changed","not_regular","request_failed","not_found"].contains(reason) {
            throw RemoteMediaError.fileChangedDuringRead
        }
    }

    // Stream even very large downloads into a sibling. Only a verified snapshot is committed.
    func download(context: ChatRemoteContext, path: String, to destination: URL) async throws {
        guard destination.isFileURL else { throw RemoteMediaError.invalidPath }
        let resolved = try Self.resolve(context:context, path:path)
        let stat = try await backend.stat(context:context, path:resolved)
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".jarvis-" + UUID().uuidString)
        let fd = Darwin.open(staging.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let handle = FileHandle(fileDescriptor:fd, closeOnDealloc:true)
        defer { try? handle.close(); try? FileManager.default.removeItem(at:staging) }
        try await stream(context:context, path:resolved, stat:stat) { try handle.write(contentsOf:$0) }
        try handle.synchronize()
        try handle.close()
        try Task.checkCancellation()
        if let type = try? FileManager.default.attributesOfItem(atPath:destination.path)[.type] as? FileAttributeType,
           type != .typeRegular { throw CocoaError(.fileWriteNoPermission) }
        guard rename(staging.path, destination.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}

enum ImageBombGuard {
    static func decodeSafeThumbnail(data: Data, maxPixelSize: Int = 1152) throws -> CGImage {
        guard data.count <= RemoteMediaLimits.maxImageBytes, maxPixelSize > 0 else { throw RemoteMediaError.imageBombRejected }
        let options = [kCGImageSourceShouldCache:false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let header = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString:Any],
              let width = header[kCGImagePropertyPixelWidth] as? Int,
              let height = header[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= RemoteMediaLimits.maxImageDimension,
              height <= RemoteMediaLimits.maxImageDimension, width * height <= RemoteMediaLimits.maxImagePixels
        else { throw RemoteMediaError.imageBombRejected }
        let thumbnail: [CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
                                         kCGImageSourceThumbnailMaxPixelSize:maxPixelSize,
                                         kCGImageSourceCreateThumbnailWithTransform:true,
                                         kCGImageSourceShouldCacheImmediately:true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnail as CFDictionary) else {
            throw RemoteMediaError.invalidImage
        }
        return image
    }
}

actor RemoteThumbnailCache {
    static let shared = RemoteThumbnailCache()
    private struct Key: Hashable {
        let server: String, instance: String, path: String
        let size: Int64, mtime: Double
    }
    private let reader: RemoteFilePreviewReader
    private var images = [Key:CGImage]()
    private var order = [Key]()
    private(set) var totalBytes = 0
    var count: Int { images.count }
    private let maxConcurrent = 2
    private var active = 0
    private var waiting = [CheckedContinuation<Void,Never>]()

    init(backend: any RemoteFSBackend = LiveRemoteFSBackend()) {
        reader = RemoteFilePreviewReader(backend:backend)
    }

    private func acquire() async {
        if active < maxConcurrent { active += 1 }
        else { await withCheckedContinuation { waiting.append($0) } }
    }

    private func release() {
        if waiting.isEmpty { active -= 1 }
        else { waiting.removeFirst().resume() }
    }

    private func remove(_ key: Key) {
        if let old = images.removeValue(forKey:key) {
            order.removeAll { $0 == key }
            totalBytes -= old.bytesPerRow * old.height
        }
    }

    func loadImage(file: TranscriptFile, context: ChatRemoteContext) async throws -> CGImage {
        await acquire()
        defer { release() }
        try Task.checkCancellation()
        let path = try RemoteFilePreviewReader.resolve(context:context, path:file.path)
        let stat = try await reader.backend.stat(context:context, path:path)
        guard stat.isRegular, stat.size >= 0 else { throw RemoteMediaError.notRegular }
        guard stat.size <= RemoteMediaLimits.maxImageBytes else { throw RemoteMediaError.imageBombRejected }
        let key = Key(server:context.serverID, instance:context.serverInstanceID, path:path, size:stat.size, mtime:stat.mtime)
        if let hit = images[key] {
            order.removeAll { $0 == key }
            order.append(key)
            return hit
        }
        let bytes = try await reader.read(context:context, resolved:path, stat:stat, maxBytes:Int64(RemoteMediaLimits.maxImageBytes))
        try Task.checkCancellation()
        let image = try await Task.detached(priority:.utility) { try ImageBombGuard.decodeSafeThumbnail(data:bytes) }.value
        try Task.checkCancellation()
        let cost = image.bytesPerRow * image.height
        if cost <= RemoteMediaLimits.lruMaxBytes {
            remove(key) // A concurrent request for this key may have finished first.
            while order.count >= RemoteMediaLimits.lruMaxItems || totalBytes + cost > RemoteMediaLimits.lruMaxBytes {
                remove(order[0])
            }
            images[key] = image
            order.append(key)
            totalBytes += cost
        }
        return image
    }

    func poster(file: TranscriptFile, context: ChatRemoteContext) async throws -> CGImage {
        await acquire()
        defer { release() }
        try Task.checkCancellation()
        let proxy = RemoteMediaRangeProxy.shared
        let url = try await proxy.register(context:context, remotePath:file.path, filename:(file.path as NSString).lastPathComponent)
        defer { Task { await proxy.unregister(token:url.deletingLastPathComponent().lastPathComponent) } }
        try Task.checkCancellation()
        let generator = AVAssetImageGenerator(asset:AVURLAsset(url:url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width:960, height:600)
        return try await generator.image(at:.zero).image
    }
}

actor RemoteMediaRangeProxy {
    static let shared = RemoteMediaRangeProxy()
    private struct Registration {
        let context: ChatRemoteContext
        let path: String
        let target: String
        var expectedStat: RemoteFileStat?
    }
    private let backend: any RemoteFSBackend
    private let queue = DispatchQueue(label:"Jarvis.media.loopback", qos:.utility)
    private var registrations = [String:Registration]()
    private var listener: NWListener?
    private var port: UInt16?
    private var pending = [CheckedContinuation<UInt16,Error>]()
    private var connections = [String:[ObjectIdentifier:NWConnection]]()

    init(backend: any RemoteFSBackend = LiveRemoteFSBackend()) { self.backend = backend }
    deinit { listener?.cancel() }

    func register(context: ChatRemoteContext, remotePath: String, filename: String) async throws -> URL {
        let path = try RemoteFilePreviewReader.resolve(context:context, path:remotePath)
        let allowed = CharacterSet(charactersIn:"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_~")
        guard !filename.isEmpty, filename != ".", filename != "..", !filename.contains("/"),
              filename.rangeOfCharacter(from:.controlCharacters) == nil,
              let name = filename.addingPercentEncoding(withAllowedCharacters:allowed) else { throw RemoteMediaError.invalidPath }
        let port = try await start()
        try Task.checkCancellation()
        let token = UUID().uuidString.replacingOccurrences(of:"-", with:"")
        let target = "/media/\(token)/\(name)"
        guard let url = URL(string:"http://127.0.0.1:\(port)\(target)") else { throw RemoteMediaError.invalidPath }
        registrations[token] = Registration(context:context, path:path, target:target)
        return url
    }

    func unregister(token: String) {
        registrations[token] = nil
        if let active = connections.removeValue(forKey:token) {
            for connection in active.values { connection.cancel() }
        }
    }

    private func start() async throws -> UInt16 {
        if let port { return port }
        if listener == nil {
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = .hostPort(host:"127.0.0.1", port:.any)
            let server = try NWListener(using:params)
            listener = server
            server.newConnectionHandler = { [weak self] connection in
                Task {
                    guard let self else { connection.cancel(); return }
                    await self.serve(connection)
                }
            }
            server.stateUpdateHandler = { [weak self, weak server] state in
                guard let server else { return }
                switch state {
                case .ready: Task { await self?.finishStart(server, port:server.port?.rawValue) }
                case .failed, .cancelled: Task { await self?.finishStart(server, port:nil) }
                default: break
                }
            }
            server.start(queue:queue)
            queue.asyncAfter(deadline:.now() + 5) { [weak self, weak server] in
                guard let server else { return }
                Task { await self?.expireStartup(server) }
            }
        }
        return try await withCheckedThrowingContinuation { pending.append($0) }
    }

    private func expireStartup(_ server: NWListener) {
        if port == nil { finishStart(server, port:nil) }
    }

    private func finishStart(_ server: NWListener, port: UInt16?) {
        guard listener === server else { return }
        self.port = port
        if port == nil {
            listener = nil
            server.cancel()
            for token in Array(registrations.keys) { unregister(token:token) }
        }
        for waiter in pending {
            if let port { waiter.resume(returning:port) }
            else { waiter.resume(throwing:RemoteMediaError.listenerUnavailable) }
        }
        pending.removeAll()
    }

    // Single byte ranges only. Keep endpoints half-open internally. Saturating large
    // decimal numbers avoids overflow while preserving suffix and end clamping.
    static func byteRange(_ value: String, size: Int64) -> Range<Int64>? {
        guard size > 0, value.prefix(6).lowercased() == "bytes=" else { return nil }
        let parts = value.dropFirst(6).split(separator:"-", omittingEmptySubsequences:false)
        guard parts.count == 2 else { return nil }
        func number(_ s: Substring) -> Int64? {
            guard !s.isEmpty, s.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            return Int64(s) ?? .max
        }
        if parts[0].isEmpty {
            guard let suffix = number(parts[1]), suffix > 0 else { return nil }
            return (size - min(suffix, size))..<size
        }
        guard let start = number(parts[0]), start < size else { return nil }
        if parts[1].isEmpty { return start..<size }
        guard let last = number(parts[1]), start <= last else { return nil }
        return start..<(min(last, size - 1) + 1)
    }

    private func headers(_ connection: NWConnection) async throws -> [String] {
        let timeout = Task {
            try await Task.sleep(for:.seconds(10))
            connection.cancel()
        }
        defer { timeout.cancel() }
        let separator = Data("\r\n\r\n".utf8)
        var data = Data()
        while data.count < 16384 {
            let bytes: Data = try await withCheckedThrowingContinuation { continuation in
                connection.receive(minimumIncompleteLength:1, maximumLength:4096) { bytes, _, _, error in
                    if let error { continuation.resume(throwing:error) }
                    else if let bytes, !bytes.isEmpty { continuation.resume(returning:bytes) }
                    else { continuation.resume(throwing:RemoteMediaError.invalidRequest) }
                }
            }
            data.append(bytes)
            if let end = data.range(of:separator), end.lowerBound <= 16384,
               let head = String(data:data[..<end.lowerBound], encoding:.utf8) {
                return head.components(separatedBy:"\r\n")
            }
        }
        throw RemoteMediaError.invalidRequest
    }

    private func send(_ bytes: Data, on connection: NWConnection) async throws {
        // Wait for Network.framework before fetching any more remote data.
        let timeout = Task {
            try await Task.sleep(for:.seconds(30))
            connection.cancel()
        }
        defer { timeout.cancel() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void,Error>) in
            connection.send(content:bytes, completion:.contentProcessed { error in
                if let error { continuation.resume(throwing:error) }
                else { continuation.resume() }
            })
        }
    }

    private func respond(_ connection: NWConnection, _ status: String, length: Int64 = 0, fields: [String] = []) async throws {
        let lines = ["HTTP/1.1 " + status, "Content-Length: \(length)", "Connection: close",
                     "Cache-Control: no-store", "X-Content-Type-Options: nosniff"] + fields + ["",""]
        try await send(Data(lines.joined(separator:"\r\n").utf8), on:connection)
    }

    private static func gone(_ error: Error) -> Bool {
        switch error {
        case RemoteFailure.untrusted, RemoteMediaError.fileChangedDuringRead, RemoteMediaError.notRegular: return true
        case RemoteFailure.service(let reason):
            return ["request_failed","not_found","file_not_found","file_changed","not_regular","forbidden_path",
                    "invalid_path","forbidden_memory"].contains(reason)
                || !SshReconnectLadder.isRetryable(SshReconnectLadder.classifyError(reason))
        case CocoaError.fileNoSuchFile, CocoaError.fileReadNoSuchFile, POSIXError.ENOENT: return true
        default: return false
        }
    }

    private func serve(_ connection: NWConnection) async {
        connection.start(queue:queue)
        defer { connection.cancel() }
        do {
            let lines = try await headers(connection)
            let request = lines[0].split(separator:" ")
            guard request.count == 3, ["HTTP/1.1","HTTP/1.0"].contains(request[2]) else {
                return try await respond(connection, "400 Bad Request")
            }
            let method = request[0]
            guard method == "GET" || method == "HEAD" else {
                return try await respond(connection, "405 Method Not Allowed", fields:["Allow: GET, HEAD"])
            }
            let target = String(request[1])
            let parts = target.split(separator:"/")
            guard parts.count == 3, let entry = registrations[String(parts[1])], entry.target == target else {
                return try await respond(connection, "404 Not Found")
            }
            let token = String(parts[1])
            var ranges = [String]()
            for line in lines.dropFirst() {
                guard let split = line.firstIndex(of:":"), !line.hasPrefix(" "), !line.hasPrefix("\t"),
                      !line[..<split].contains(where:\.isWhitespace) else {
                    return try await respond(connection, "400 Bad Request")
                }
                if line[..<split].lowercased() == "range" {
                    ranges.append(line[line.index(after:split)...].trimmingCharacters(in:.whitespaces))
                }
            }
            let id = ObjectIdentifier(connection)
            connections[token, default:[:]][id] = connection
            defer {
                connections[token]?[id] = nil
                if connections[token]?.isEmpty == true { connections[token] = nil }
            }
            var committed = false
            do {
                let stat = try await backend.stat(context:entry.context, path:entry.path)
                guard stat.isRegular, stat.size >= 0 else { throw RemoteMediaError.notRegular }
                guard var current = registrations[token] else { return }
                if let pinned = current.expectedStat, !pinned.matches(stat) { throw RemoteMediaError.fileChangedDuringRead }
                current.expectedStat = stat
                registrations[token] = current
                let mime = stat.mime.range(of:#"^[a-zA-Z0-9.+_-]+/[a-zA-Z0-9.+_-]+\z"#, options:.regularExpression) == nil
                    ? "application/octet-stream" : stat.mime
                var fields = ["Accept-Ranges: bytes", "Content-Type: " + mime]
                var range = Int64(0)..<stat.size
                if let raw = ranges.first {
                    guard ranges.count == 1, let requested = Self.byteRange(raw, size:stat.size) else {
                        return try await respond(connection, "416 Range Not Satisfiable",
                                                 fields:["Accept-Ranges: bytes", "Content-Range: bytes */\(stat.size)"])
                    }
                    range = requested
                    fields.append("Content-Range: bytes \(range.lowerBound)-\(range.upperBound - 1)/\(stat.size)")
                }
                let status = ranges.isEmpty ? "200 OK" : "206 Partial Content"
                let length = range.upperBound - range.lowerBound
                if method == "HEAD" || range.isEmpty {
                    return try await respond(connection, status, length:length, fields:fields)
                }
                var offset = range.lowerBound
                while offset < range.upperBound {
                    guard registrations[token] != nil else { return }
                    let count = Int(min(Int64(RemoteMediaLimits.rangeChunkSize), range.upperBound - offset))
                    let reply = try await backend.readChunk(context:entry.context, path:entry.path, offset:offset, length:count)
                    try stat.validate(reply, offset:offset, length:count)
                    guard registrations[token] != nil else { return }
                    if !committed {
                        committed = true
                        try await respond(connection, status, length:length, fields:fields)
                    }
                    try await send(reply.data, on:connection)
                    offset += Int64(count)
                }
            } catch {
                let gone = Self.gone(error)
                if gone {
                    connections[token]?[id] = nil
                    unregister(token:token)
                }
                // A partial success response must end short, never with a second HTTP header.
                if !committed { try await respond(connection, gone ? "410 Gone" : "502 Bad Gateway") }
            }
        } catch { /* Client disconnect, malformed packet, or stalled reader. */ }
    }
}
