import Combine
import ImageIO
import SwiftUI

/// Only the two public display fields belong in the desktop profile. The gh CLI owns authentication.
struct GitHubProfile: Codable, Sendable {
    let login: String
    let png: Data?

    static func valid(_ name: String) -> Bool {
        // Enterprise managed accounts can include an underscore in their GitHub.com login.
        !name.isEmpty && name.utf8.count <= 100
            && name.utf8.allSatisfy {
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
            }
    }

    static func valid(_ url: URL) -> Bool {
        url.scheme == "https" && url.host?.lowercased() == "avatars.githubusercontent.com"
            && url.user == nil && url.password == nil && url.port == nil && url.fragment == nil
            && url.path.range(of: #"^/u/[0-9]+$"#, options: .regularExpression) != nil
    }

    private struct Viewer: Decodable {
        let login: String
        let avatarUrl: String?
    }

    private static func viewer() throws -> Viewer {
        let file = FileManager.default
        let home = file.homeDirectoryForCurrentUser
        let paths = [
            "/opt/homebrew/bin", "/usr/local/bin", home.appendingPathComponent(".local/bin").path,
            "/usr/bin", "/bin", "/usr/sbin", "/sbin",
        ]
        guard let path = paths.map({ $0 + "/gh" }).first(where: file.isExecutableFile(atPath:))
        else { throw CocoaError(.fileNoSuchFile) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = [
            "api", "--hostname", "github.com", "graphql", "--raw-field",
            "query=query { viewer { login avatarUrl(size: 192) } }", "--jq", ".data.viewer",
        ]
        process.environment = [
            "HOME": home.path, "PATH": paths.joined(separator: ":"), "GH_PROMPT_DISABLED": "1",
            "GH_NO_UPDATE_NOTIFIER": "1", "GH_NO_EXTENSION_UPDATE_NOTIFIER": "1", "GH_PAGER": "cat",
        ]
        process.currentDirectoryURL = home
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        defer {
            if process.isRunning { process.terminate() }
            try? pipe.fileHandleForReading.close()
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 12) { [weak process] in
            if let process, process.isRunning { process.terminate() }
        }
        var data = Data()
        while let chunk = try pipe.fileHandleForReading.read(upToCount: 4096), !chunk.isEmpty {
            guard data.count + chunk.count <= 8192 else { throw CocoaError(.fileReadTooLarge) }
            data += chunk
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.fileReadUnknown) }
        return try JSONDecoder().decode(Viewer.self, from: data)
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private static func download(_ url: URL) async throws -> Data? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 12
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let limit = 1_048_576
        let (stream, reply) = try await session.bytes(from: url)
        guard let http = reply as? HTTPURLResponse, http.statusCode == 200,
            http.expectedContentLength <= limit,
            ["image/jpeg", "image/png", "image/gif", "image/webp"].contains(http.mimeType ?? "")
        else { return nil }
        var data = Data()
        for try await byte in stream {
            guard data.count < limit else { return nil }
            data.append(byte)
        }
        guard let image = thumbnail(data) else { return nil }
        let result = NSMutableData()
        guard let encoder = CGImageDestinationCreateWithData(result, "public.png" as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(encoder, image, nil)
        return CGImageDestinationFinalize(encoder) ? result as Data : nil
    }

    static func thumbnail(_ data: Data) -> CGImage? {
        guard data.count <= 1_048_576,
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int,
            (1...4096).contains(width), (1...4096).contains(height)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: 192, kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func fetch() async -> GitHubProfile? {
        guard !Task.isCancelled, let viewer = try? viewer(), valid(viewer.login), !Task.isCancelled else {
            return nil
        }
        var png: Data?
        if let raw = viewer.avatarUrl, let url = URL(string: raw), valid(url) {
            png = try? await download(url)
        }
        return GitHubProfile(login: viewer.login, png: png)
    }
}

@MainActor final class GitHubIdentity: ObservableObject {
    static let shared = GitHubIdentity()
    enum Status { case idle, loading, ready, partial, unavailable, stale, disabled, sessionOnly, removalFailed }
    @Published private(set) var login: String?
    @Published private(set) var avatar: NSImage?
    @Published private(set) var status = Status.idle
    private let disabledKey = "jarvis.profile.github.disabled"
    private let defaults: UserDefaults
    private let file: URL
    private let fetch: @Sendable () async -> GitHubProfile?
    private var current: Task<GitHubProfile?, Never>?
    private var requestID = UUID()
    private var attempted = false
    var enabled: Bool { !defaults.bool(forKey: disabledKey) }

    init(
        folder: URL = ConnectorBridge.home.appendingPathComponent("desktop"), defaults: UserDefaults = .standard,
        fetch: @escaping @Sendable () async -> GitHubProfile? = { await GitHubProfile.fetch() }
    ) {
        self.defaults = defaults
        self.fetch = fetch
        self.file = folder.appendingPathComponent("github-profile-v1.plist")
        #if !JARVIS_PREVIEW
            guard enabled else {
                status = .disabled
                return
            }
            guard
                let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                values.isRegularFile == true, values.isSymbolicLink != true,
                let bytes = values.fileSize, bytes < 1_100_000, let data = try? Data(contentsOf: file),
                let profile = try? PropertyListDecoder().decode(GitHubProfile.self, from: data),
                GitHubProfile.valid(profile.login)
            else { return }
            display(profile)
        #endif
    }

    private func display(_ profile: GitHubProfile) {
        login = profile.login
        avatar = profile.png.flatMap(GitHubProfile.thumbnail).map { NSImage(cgImage: $0, size: .zero) }
        status = avatar == nil ? .partial : .ready
    }

    func bootstrap() async {
        guard !attempted, enabled else { return }
        attempted = true
        if login == nil || avatar == nil { await refresh() }
    }

    func refresh() async {
        #if !JARVIS_PREVIEW
            guard current == nil else { return }
            if !enabled { defaults.set(false, forKey: disabledKey) }
            attempted = true
            status = .loading
            let id = UUID()
            requestID = id
            let task = Task.detached(priority: .utility) { [fetch] in await fetch() }
            current = task
            let profile = await task.value
            guard requestID == id, enabled else { return }
            current = nil
            guard let profile, GitHubProfile.valid(profile.login) else {
                status = login == nil ? .unavailable : .stale
                return
            }
            if profile.login == login, profile.png == nil, avatar != nil {
                status = .stale
                return
            }
            display(profile)
            do {
                let fm = FileManager.default
                try fm.createDirectory(
                    at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700])
                try PropertyListEncoder().encode(profile).write(to: file, options: .atomic)
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            } catch { status = .sessionOnly }
        #endif
    }

    func disconnect() {
        #if !JARVIS_PREVIEW
            defaults.set(true, forKey: disabledKey)
            requestID = UUID()
            current?.cancel()
            current = nil
            login = nil
            avatar = nil
            status = .disabled
            do {
                let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true || values.isSymbolicLink == true else {
                    status = .removalFailed
                    return
                }
                try FileManager.default.removeItem(at: file)
            } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                return
            } catch {
                status = .removalFailed
            }
        #endif
    }
}

struct IdentityAvatar: View {
    let size: CGFloat
    @EnvironmentObject private var app: JarvisStore
    @ObservedObject private var profile = GitHubIdentity.shared
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        ZStack {
            if let image = profile.avatar {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFill()
            } else {
                LinearGradient(
                    colors: [Color(red: 0.44, green: 0.47, blue: 0.68), Color(red: 0.23, green: 0.23, blue: 0.32)],
                    startPoint: .topLeading, endPoint: .bottomTrailing)
                Text(String((app.userName.isEmpty ? "M" : app.userName).prefix(1)).uppercased())
                    .deskFont(.system(size: size * 0.41, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white).lineLimit(1)
            }
        }
        .frame(width: size, height: size).clipShape(Circle())
        .overlay(Circle().strokeBorder(.white.opacity(0.27), lineWidth: 0.8))
        .shadow(color: .black.opacity(0.09), radius: 3, y: 1)
        .animation(reduced ? nil : .smooth(duration: 0.22), value: profile.avatar != nil)
        .accessibilityHidden(true)
    }
}
