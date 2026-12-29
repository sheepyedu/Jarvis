import Foundation

struct FinanceConfig: Sendable {
    let clientID: String
    let callbackPath: String
    let authorizationPath = "/work/authorize"
    static let origin = "https://finance.memorax.net"

    static var current: FinanceConfig? {
        #if DEBUG && JARVIS_FINANCE_WORK_TEST
        return FinanceConfig(clientID: "memorax-work-macos", callbackPath: "/work/callback")
        #else
        let info = Bundle.main.infoDictionary
        guard let client = info?["FinanceClientID"] as? String,
              let path = info?["FinanceCallbackPath"] as? String,
              client != "memorax-work-macos",
              client.range(of: #"^[a-zA-Z0-9_-]{1,128}$"#, options: .regularExpression) != nil,
              path.range(of: #"^/[a-zA-Z0-9_/-]{1,200}$"#, options: .regularExpression) != nil,
              !path.contains("//") else { return nil }
        return FinanceConfig(clientID: client, callbackPath: path)
        #endif
    }
}

enum FinanceFailure: Error, Equatable, Sendable {
    case configuration, unavailable, locked, storage, expired, invalid, network, denied, timeout
    case remoteLogout, localLogout, rateLimited
}

struct FinanceBackoff: Error, Sendable {
    let seconds: TimeInterval
}

struct FinanceAuthorization: Sendable {
    let code: String
    let verifier: String
    let redirectURI: String
}

// The transport validates the envelope, scopes, token type and identity.
struct FinanceGrant: Sendable {
    let accountID: String
    let sessionID: String
    let sessionExpiresAt: Date
    let refreshToken: String
    let accessToken: String
    let expiresIn: Int
    let accessExpiresAt: Date
    let serverDate: Date
}

protocol FinanceKeys: Sendable {
    func create(ref: String) throws -> String
    func proof(ref: String, url: URL, nonce: String?) throws -> String
    func read(ref: String) throws -> Data?
    func put(_ data: Data, ref: String) throws
    func remove(ref: String) throws
    func dropKey(ref: String) throws
}

protocol FinanceTransport: Sendable {
    func exchange(_ authorization: FinanceAuthorization, ref: String) async throws -> FinanceGrant
    func refresh(_ token: String, ref: String, beforeP1: @escaping @Sendable () async throws -> Void,
                 beforeP2: @escaping @Sendable () async throws -> Void) async throws -> FinanceGrant
    func me(accessToken: String, accountID: String) async throws -> String
    func logout(_ token: String, ref: String) async throws
}

protocol FinanceBrowser: Sendable {
    func authorize(jkt: String) async throws -> FinanceAuthorization
}
