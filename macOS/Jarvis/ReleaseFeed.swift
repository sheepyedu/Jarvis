import CryptoKit
import Security
import Darwin
import Foundation

/// A verified manifest. All installation-relevant values come from the signed payload.
struct ReleaseOffer: Equatable, Sendable {
    let build: Int
    let version: String
    let notes: String
    let bytes: Int
    let sha256: String
    let bundleID: String
    let manifest: Data
    fileprivate var source: URL?

    static func == (left: ReleaseOffer, right: ReleaseOffer) -> Bool {
        left.manifest == right.manifest
    }

    fileprivate init(_ record: ReleaseFeed.Record, manifest: Data) {
        self.build = record.build
        self.version = record.version
        self.notes = record.notes
        self.bytes = record.bytes
        self.sha256 = record.sha256
        self.bundleID = record.bundleID
        self.manifest = manifest
    }
}

enum ReleaseFeed {
    static let executableName = "MemoraX Work"
    static let appName = executableName + ".app"
    static let executablePath = "Contents/MacOS/" + executableName
    static let bundleID = "local.jarvis.desktop"
    static let publishedManifest = URL(string: "https://syhy.work/jarvis/stable/manifest.json")!
    static let preference = "jarvis.update.feed.v1"
    static let directRetryPreference = "jarvis.update.directRetry.v1"

    // Applies only to public, fixed first-party paths. Never retry a rejected HTTP
    // response, a partial archive, cancellation, a certificate error or a custom feed.
    static func mayRetryDirect(_ url: URL, enabled: Bool) -> Bool {
        guard enabled else { return false }
        if url == publishedManifest { return true }
        return url.absoluteString.wholeMatch(of: #/https:\/\/syhy\.work\/jarvis\/stable\/Jarvis-[1-9][0-9]*\.zip/#)
            != nil
    }
    static let maxBytes = 256 * 1024 * 1024
    static let maxManifest = 64 * 1024
    static let maxNotes = 8192
    static let context = Data("local.jarvis.desktop/release/v1\0".utf8)
    static var localManifest: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
            "Library/Application Support/Jarvis-Releases/stable/manifest.json")
    }
    static var cache: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
            "Library/Caches/local.jarvis.desktop/updates")
    }

    enum ResponseIssue: Error { case http(Int), unexpectedResponse }
    enum Failure: String, Error, Sendable {
        case invalidSource, invalidManifest, badSignature, invalidApp, invalidFile, sizeLimit, digestMismatch,
            transport
    }

    struct Record: Codable, Sendable {
        var schema = 1
        var channel = "stable"
        var bundleID: String
        var build: Int
        var version: String
        var notes: String
        var bytes: Int
        var sha256: String
        var archive: String
    }
    struct Envelope: Codable {
        let payload: Data
        let signature: Data
    }

    static func encode<T: Encodable>(_ item: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(item)
    }

    static func check() async throws -> ReleaseOffer? {
        let url = try endpoint(UserDefaults.standard.string(forKey: preference))
        return try await check(at: url, installedApp: Bundle.main.bundleURL)
    }

    typealias ProgressHandler = @Sendable (Double) -> Void
    static func download(_ offer: ReleaseOffer, progress: ProgressHandler? = nil) async throws -> URL {
        let source = try endpoint(UserDefaults.standard.string(forKey: preference))
        return try await download(
            offer, from: source, installedApp: Bundle.main.bundleURL, cache: cache, progress: progress)
    }

    /// Remote configuration is a full HTTPS manifest URL. The archive is always
    /// a fixed sibling and redirects are refused, including cross-origin redirects.
    static func endpoint(_ value: String?) throws -> URL {
        guard let value, !value.isEmpty else { return publishedManifest }
        if value == "local" { return localManifest }
        guard value.utf8.count <= 2048,
            let c = URLComponents(string: value), c.scheme?.lowercased() == "https",
            let host = c.host, !host.isEmpty, c.user == nil, c.password == nil, c.query == nil, c.fragment == nil,
            (1...65535).contains(c.port ?? 443),
            c.percentEncodedPath.wholeMatch(of: #//(?:[A-Za-z0-9_-][A-Za-z0-9_.-]*/)*manifest\.json/#) != nil,
            let url = c.url
        else { throw Failure.invalidSource }
        return url
    }

    static func check(at source: URL, installedApp: URL) async throws -> ReleaseOffer? {
        let data: Data
        if source.isFileURL {
            if !FileManager.default.fileExists(atPath: source.path) { return nil }
            data = try read(source, limit: maxManifest)
        } else {
            guard try endpoint(source.absoluteString) == source else { throw Failure.invalidSource }
            data = try await fetchManifest {
                try await Fetcher.request(source, limit: maxManifest)
            }
        }
        var result = try verify(manifest: data, installedApp: installedApp)
        result?.source = source
        return result
    }

    // One retry on the same route for a brief startup network interruption.
    // A rejected response, TLS issue, invalid signature or partial download never qualifies.
    static func fetchManifest(_ request: () async throws -> Data) async throws -> Data {
        do { return try await request() }
        catch let error as URLError where [.networkConnectionLost, .notConnectedToInternet,
            .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed].contains(error.code) {
            try await Task.sleep(for:.milliseconds(1500))
            try Task.checkCancellation()
            return try await request()
        }
    }

    /// Called both before download and by the independent installation helper.
    static func verify(manifest: Data, installedApp: URL) throws -> ReleaseOffer? {
        let app = try identity(installedApp)
        let offer = try authenticate(manifest, key: app.key)
        return offer.build > app.build ? offer : nil
    }

    static func identity(_ app: URL) throws -> (build: Int, version: String, key: Data) {
        let data = try read(app.appendingPathComponent("Contents/Info.plist"), limit: 1024 * 1024)
        guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            info["CFBundleIdentifier"] as? String == bundleID,
            info["CFBundleExecutable"] as? String == executableName,
            let raw = info["CFBundleVersion"] as? String, let build = Int(raw), build > 0, String(build) == raw,
            let version = info["CFBundleShortVersionString"] as? String, validVersion(version)
        else { throw Failure.invalidApp }
        let publicData = try read(app.appendingPathComponent("Contents/Resources/UpdatePublicKey.txt"), limit: 128)
        guard
            let key = Data(
                base64Encoded: String(decoding: publicData, as: UTF8.self).trimmingCharacters(
                    in: .whitespacesAndNewlines)),
            key.count == 32
        else { throw Failure.invalidApp }
        return (build, version, key)
    }

    // The signed update manifest authenticates the archive. macOS privacy
    // decisions also depend on the installed program's designated requirement.
    static func designated(_ app:URL) throws -> (SecRequirement, String) {
        var code:SecStaticCode?
        var requirement:SecRequirement?
        var text:CFString?
        let flags = SecCSFlags(rawValue:0)
        guard SecStaticCodeCreateWithPath(app as CFURL,flags,&code) == errSecSuccess,let code,
              SecCodeCopyDesignatedRequirement(code,flags,&requirement) == errSecSuccess,let requirement,
              SecRequirementCopyString(requirement,flags,&text) == errSecSuccess,let text
        else {throw Failure.invalidApp}
        return (requirement,text as String)
    }
    static func checkContinuity(current:URL,candidate:URL) throws -> Bool {
        let (rule,description) = try designated(current)
        var code:SecStaticCode?
        let flags = SecCSFlags(rawValue:0)
        guard SecStaticCodeCreateWithPath(candidate as CFURL,flags,&code) == errSecSuccess,let code,
              SecStaticCodeCheckValidity(code,flags,nil) == errSecSuccess else {throw Failure.invalidApp}
        if SecStaticCodeCheckValidity(code,flags,rule) == errSecSuccess {return true}
        // Legacy local builds have only a version-specific hash. A stable identity
        // must never silently switch teams or regress to ad hoc.
        guard description.hasPrefix("cdhash ") else {throw Failure.badSignature}
        return false
    }

    static func validVersion(_ version: String) -> Bool {
        version.wholeMatch(of: #/[0-9]{1,8}(?:\.[0-9]{1,8}){1,2}/#) != nil
    }

    static func authenticate(_ data: Data, key: Data) throws -> ReleaseOffer {
        guard data.count <= maxManifest,
            let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
            try encode(envelope) == data, envelope.signature.count == 64,
            let verifier = try? Curve25519.Signing.PublicKey(rawRepresentation: key),
            verifier.isValidSignature(envelope.signature, for: context + envelope.payload)
        else { throw Failure.badSignature }
        guard let record = try? JSONDecoder().decode(Record.self, from: envelope.payload),
            try encode(record) == envelope.payload, record.schema == 1, record.channel == "stable",
            record.bundleID == bundleID, record.build > 0, validVersion(record.version),
            record.notes.utf8.count <= maxNotes, !record.notes.contains("\0"),
            (1...maxBytes).contains(record.bytes),
            record.archive == "Jarvis-\(record.build).zip",
            record.sha256.wholeMatch(of: #/[0-9a-f]{64}/#) != nil
        else { throw Failure.invalidManifest }
        return ReleaseOffer(record, manifest: data)
    }

    /// Stream through a bounded descriptor, refusing links and changes to length.
    static func stream(_ url: URL, limit: Int, consume: (Data) throws -> Void) throws {
        guard url.isFileURL, url.resolvingSymlinksInPath().path == url.path else { throw Failure.invalidFile }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw Failure.invalidFile }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw Failure.invalidFile }
        guard info.st_size > 0, info.st_size <= limit else { throw Failure.sizeLimit }
        var length = 0
        while let bytes = try handle.read(upToCount: 256 * 1024), !bytes.isEmpty {
            try Task.checkCancellation()
            length += bytes.count
            guard length <= info.st_size else { throw Failure.sizeLimit }
            try consume(bytes)
        }
        guard length == info.st_size else { throw Failure.sizeLimit }
    }

    static func read(_ url: URL, limit: Int) throws -> Data {
        var data = Data()
        try stream(url, limit: limit) { data.append($0) }
        return data
    }

    static func digest(_ file: URL) throws -> (bytes: Int, sha256: String) {
        var hash = SHA256()
        var count = 0
        try stream(file, limit: maxBytes) {
            hash.update(data: $0)
            count += $0.count
        }
        return (count, hash.finalize().map { String(format: "%02x", $0) }.joined())
    }

    static func verifyArchive(_ url: URL, offer: ReleaseOffer) throws {
        let result = try digest(url)
        guard result.bytes == offer.bytes else { throw Failure.sizeLimit }
        guard result.sha256 == offer.sha256 else { throw Failure.digestMismatch }
    }

    static func download(
        _ offer: ReleaseOffer, from source: URL, installedApp: URL, cache: URL, progress: ProgressHandler? = nil
    ) async throws -> URL {
        guard try verify(manifest: offer.manifest, installedApp: installedApp) == offer else {
            throw Failure.invalidManifest
        }
        guard offer.source == nil || offer.source == source else { throw Failure.invalidSource }
        if !source.isFileURL {
            guard try endpoint(source.absoluteString) == source else { throw Failure.invalidSource }
        }
        let name = "Jarvis-\(offer.build).zip"
        let sourceZip = source.deletingLastPathComponent().appendingPathComponent(name)
        let fm = FileManager.default
        guard cache.resolvingSymlinksInPath().path == cache.path else { throw Failure.invalidFile }
        try fm.createDirectory(at: cache, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let folder = cache.appendingPathComponent(UUID().uuidString)
        guard mkdir(folder.path, 0o700) == 0 else { throw Failure.invalidFile }
        var verified = false
        defer { if !verified { try? fm.removeItem(at: folder) } }
        let file = folder.appendingPathComponent(name)
        let fd = open(file.path, O_WRONLY | O_CLOEXEC | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw Failure.invalidFile }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        if sourceZip.isFileURL {
            try stream(sourceZip, limit: offer.bytes) { try output.write(contentsOf: $0) }
        } else {
            _ = try await Fetcher.request(sourceZip, limit: offer.bytes, output: output, progress: progress)
        }
        try output.synchronize()
        try output.close()
        try verifyArchive(file, offer: offer)
        let manifest = folder.appendingPathComponent("manifest.json")
        guard fm.createFile(atPath: manifest.path, contents: offer.manifest, attributes: [.posixPermissions: 0o600])
        else { throw Failure.invalidFile }
        verified = true
        progress?(1)
        return file
    }
}

/// URLSession serializes these delegate callbacks. Only manifests enter memory;
/// archive chunks are written directly into a fresh private directory.
private final class Fetcher: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let url: URL
    let limit: Int
    let output: FileHandle?
    var received = 0
    private var progress: ReleaseFeed.ProgressHandler?
    private var reported = 0
    var data = Data()
    var failed = false
    var responseIssue: ReleaseFeed.ResponseIssue?
    let completion: CheckedContinuation<Data, Error>

    init(_ url: URL, _ limit: Int, _ output: FileHandle?, _ completion: CheckedContinuation<Data, Error>) {
        self.url = url
        self.limit = limit
        self.output = output
        self.completion = completion
    }

    static func request(
        _ url: URL, limit: Int, output: FileHandle? = nil, progress: ReleaseFeed.ProgressHandler? = nil
    ) async throws -> Data {
        let allow = ReleaseFeed.mayRetryDirect(
            url, enabled: UserDefaults.standard.object(forKey: ReleaseFeed.directRetryPreference) as? Bool ?? true)
        do {
            return try await transfer(
                url, limit: limit, output: output, progress: progress, direct: false, timeout: allow ? 10 : 30)
        } catch let error as URLError where error.code == .timedOut && allow {
            try Task.checkCancellation()
            return try await transfer(
                url, limit: limit, output: output, progress: progress, direct: true, timeout: 30)
        }
    }

    static func transfer(
        _ url: URL, limit: Int, output: FileHandle?, progress: ReleaseFeed.ProgressHandler?, direct: Bool,
        timeout: TimeInterval
    ) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        if direct { config.connectionProxyDictionary = [:] }
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = output == nil ? 45 : 600
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                var request = URLRequest(url: url)
                request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
                let task = session.dataTask(with: request)
                let receiver = Fetcher(url, limit, output, continuation)
                receiver.progress = progress
                task.delegate = receiver
                task.resume()
            }
        } onCancel: {
            session.invalidateAndCancel()
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == url,
            http.expectedContentLength <= Int64(limit),
            (http.value(forHTTPHeaderField: "Content-Encoding") ?? "identity").lowercased() == "identity"
        else {
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                responseIssue = .http(http.statusCode)
            } else {
                responseIssue = .unexpectedResponse
            }
            failed = true
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        guard !failed, chunk.count <= limit - received else {
            failed = true
            dataTask.cancel()
            return
        }
        received += chunk.count
        do {
            if let output {
                try output.write(contentsOf: chunk)
                let percent = (received * 100) / limit
                if percent > reported && percent < 100 {
                    reported = percent
                    progress?(Double(percent) / 100)
                }
            } else {
                data.append(chunk)
            }
        } catch {
            failed = true
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let responseIssue {
            completion.resume(throwing:responseIssue)
        } else if !failed, received == 0, let urlError = error as? URLError {
            completion.resume(throwing: urlError)
        } else if failed || error != nil || received == 0 {
            completion.resume(throwing: ReleaseFeed.Failure.transport)
        } else {
            completion.resume(returning: data)
        }
    }
}
