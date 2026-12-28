import Foundation

/// These failures happen outside the model's submission contract. Store only
/// the category, never a provider response, command line or credential.
enum DreamInterruption: String, Error {
    case quota = "quota_exhausted"
    case offline = "provider_offline"
    case startup = "cli_unavailable"
    case busy = "provider_busy"

    static func detect(_ data: Data) -> Self? {
        for diagnostic in WorkBridge.diagnostics(data).reversed() {
            if let result = classify(diagnostic) { return result }
        }
        return nil
    }

    static func classify(_ text: String) -> Self? {
        let message = text.lowercased()
        func has(_ terms: [String]) -> Bool { terms.contains(where: message.contains) }
        if has(["insufficient_quota", "usage_limit_reached", "usage limit", "quota exceeded",
                "exceeded your current quota", "out of credits", "insufficient credits", "额度已用尽"]) {
            return .quota
        }
        if has(["rate_limit", "rate limit", "too many requests", "server overloaded", "server_error",
                "service unavailable", "bad gateway", "gateway timeout"]) ||
            message.range(of: #"\b(429|50[0234])\b"#, options: .regularExpression) != nil { return .busy }
        if has(["connection reset", "connection refused", "connection closed", "network is unreachable",
                "stream disconnected", "error sending request", "timed out", "network connection",
                "dns error", "failed to connect", "internet connection", "connection failed"]) { return .offline }
        return nil
    }

    func message(_ en: Bool) -> String {
        switch self {
        case .quota: return en ? "The model's usage limit was reached." : "模型可用额度已用尽。"
        case .offline: return en ? "The connection to the model was interrupted." : "连接模型服务时网络中断或超时。"
        case .startup: return en ? "Codex CLI is not ready. Check the installation and sign-in." : "Codex CLI 尚未就绪，请检查安装和登录状态。"
        case .busy: return en ? "The model service is busy or rate limited." : "模型服务暂时繁忙或请求受限。"
        }
    }
}

/// A bounded diagnostic tail for Codex failures reported only on stderr.
/// Drain concurrently to avoid blocking the child. No raw output reaches UI or disk.
final class DreamErrorPipe: @unchecked Sendable {
    let pipe = Pipe()
    private let lock = NSLock()
    private let done = DispatchGroup()
    private var tail = Data()

    func drain() {
        done.enter()
        DispatchQueue.global(qos: .utility).async { [self] in
            defer { done.leave() }
            while let chunk = try? pipe.fileHandleForReading.read(upToCount: 8192), !chunk.isEmpty {
                lock.lock()
                tail.append(chunk)
                if tail.count > 16384 { tail.removeFirst(tail.count - 16384) }
                lock.unlock()
            }
        }
    }

    func failure() -> Error? {
        _ = done.wait(timeout: .now() + .milliseconds(200))
        lock.lock()
        defer { lock.unlock() }
        let message = String(decoding: tail, as: UTF8.self).lowercased()
        if message.contains("not logged in") || message.contains("login required") ||
            message.contains("invalid_api_key") || message.contains("401 unauthorized") {
            return WorkIssue.authorization
        }
        return DreamInterruption.classify(message)
    }
}

struct DreamRetry: Codable, Equatable {
    let code: String
    let count: Int
    let next: Date

    static func scheduled(_ code: String, previous: DreamRetry?, now: Date, account: WorkAccount?) -> Self? {
        guard DreamInterruption(rawValue: code) != nil || code == "authorization" else { return nil }
        let count = previous?.code == code ? min(max(previous?.count ?? 0, 0), 999) + 1 : 1
        let exhausted = code == DreamInterruption.quota.rawValue
        let base = exhausted ? 900 : (code == "authorization" ? 300 : 60)
        let seconds = min(exhausted ? 3600 : 1800, base * (1 << min(5, count - 1)))
        var next = now.addingTimeInterval(Double(seconds))
        if exhausted, let account, !account.apiLogin, !account.unlimited,
           let reset = account.limits.filter({ $0.remaining == 0 }).compactMap(\.reset)
               .filter({ $0 > now && $0.timeIntervalSince(now) <= 8 * 86400 }).max() {
            next = reset.addingTimeInterval(5)
        }
        return Self(code: code, count: count, next: next)
    }
}

/// Propagates only to this run and its structured first-pass/report tasks.
/// A timer can retry transport failures, but cannot release a receipt limit.
enum DreamResume {
    @TaskLocal static var authorizedProbe = false
    @TaskLocal static var manual = false
}
