import Foundation

// DNS and connection establishment failed before HTTP delivery.
struct FinanceNotConnected: Error {}

struct FinanceAuthClient: FinanceTransport {
    typealias Sender = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    private typealias Object = [String: Any]
    private let config: FinanceConfig
    private let keys: any FinanceKeys
    private let send: Sender

    init(config: FinanceConfig, keys: any FinanceKeys, send: @escaping Sender = { try await FinanceHTTP.send($0) }) {
        self.config = config
        self.keys = keys
        self.send = send
    }

    private enum Endpoint: String {
        case token = "desktop/token", me, logout = "desktop/logout"

        var url: URL { URL(string: FinanceConfig.origin + "/account/api/v1/auth/" + rawValue)! }

        func request() -> URLRequest {
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 15)
            request.httpMethod = self == .me ? "GET" : "POST"
            request.httpShouldHandleCookies = false
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("no-cache, no-store", forHTTPHeaderField: "Cache-Control")
            return request
        }
    }

    static func validSecret(_ value: String) -> Bool {
        value.wholeMatch(of: #/[a-zA-Z0-9_-]{43}/#) != nil
    }

    func exchange(_ authorization: FinanceAuthorization, ref: String) async throws -> FinanceGrant {
        let uri = authorization.redirectURI
        guard Self.validSecret(authorization.code), Self.validSecret(authorization.verifier),
              let port = URLComponents(string: uri)?.port, (1...65535).contains(port),
              uri == "http://127.0.0.1:\(port)" + config.callbackPath else { throw FinanceFailure.invalid }
        let reply = try await post(.token, ref: ref, fields: [
            "grant_type": "authorization_code", "code": authorization.code,
            "code_verifier": authorization.verifier, "redirect_uri": uri
        ])
        return try grant(reply)
    }

    func refresh(_ token: String, ref: String,
                 beforeP1: @escaping @Sendable () async throws -> Void,
                 beforeP2: @escaping @Sendable () async throws -> Void) async throws -> FinanceGrant {
        guard Self.validSecret(token) else { throw FinanceFailure.invalid }
        let reply = try await post(.token, ref: ref, fields: [
            "grant_type": "refresh_token", "refresh_token": token
        ], beforeP1: beforeP1, beforeP2: beforeP2)
        let rotated = try grant(reply)
        guard rotated.refreshToken != token else { throw FinanceFailure.invalid }
        return rotated
    }

    func logout(_ token: String, ref: String) async throws {
        guard Self.validSecret(token) else { throw FinanceFailure.invalid }
        let reply = try await post(.logout, ref: ref, fields: ["refresh_token": token])
        guard try reply.result() is NSNull else { throw FinanceFailure.invalid }
    }

    func me(accessToken: String, accountID: String) async throws -> String {
        guard Self.validBearer(accessToken) else { throw FinanceFailure.invalid }
        var request = Endpoint.me.request()
        request.setValue("Bearer " + accessToken, forHTTPHeaderField: "Authorization")
        let reply = try await perform(request)
        if reply.http.statusCode == 429 || reply.http.statusCode == 503 { throw reply.backoff }
        if (500...599).contains(reply.http.statusCode) { throw FinanceFailure.network }
        let account = try identity(reply.result())
        guard account.id == accountID else { throw FinanceFailure.denied }
        return account.email
    }

    // Serialize once. Nothing other than an authentic challenge can schedule P2.
    private func post(_ endpoint: Endpoint, ref: String, fields: [String: String],
                      beforeP1: @Sendable () async throws -> Void = {},
                      beforeP2: @Sendable () async throws -> Void = {}) async throws -> Reply {
        let deadline = ContinuousClock.now + .seconds(endpoint == .logout ? 3 : 60)
        var request = endpoint.request()
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var payload = fields
        payload["client_id"] = config.clientID
        request.httpBody = try JSONEncoder().encode(payload)
        var nonce: String?
        for round in 1...2 {
            try Task.checkCancellation()
            let proof = try keys.proof(ref: ref, url: endpoint.url, nonce: nonce)
            guard !proof.isEmpty else { throw FinanceFailure.invalid }
            request.setValue(proof, forHTTPHeaderField: "DPoP")
            if round == 1 { try await beforeP1() } else { try await beforeP2() }
            let left = ContinuousClock.now.duration(to: deadline).components
            let seconds = Double(left.seconds) + Double(left.attoseconds) / 1e18
            guard seconds > 0 else { throw FinanceFailure.timeout }
            request.timeoutInterval = min(15, seconds)
            let reply = try await perform(request)
            if round == 2 { return reply }
            if reply.http.statusCode == 429, reply.error == "account.common.request.rate_limited" {
                throw reply.backoff
            }
            guard reply.http.statusCode == 400, reply.error == "account.desktop.dpop.use_dpop_nonce",
                  let challenge = reply.http.value(forHTTPHeaderField: "DPoP-Nonce"),
                  Self.validSecret(challenge) else { throw FinanceFailure.invalid }
            nonce = challenge
        }
        throw FinanceFailure.invalid
    }

    private func perform(_ request: URLRequest) async throws -> Reply {
        try Task.checkCancellation()
        let data: Data, http: HTTPURLResponse
        do {
            (data, http) = try await send(request)
        } catch {
            try Task.checkCancellation()
            if let failure = error as? FinanceFailure { throw failure }
            switch (error as? URLError)?.code {
            case .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost, .notConnectedToInternet:
                throw FinanceNotConnected()
            case .timedOut: throw FinanceFailure.timeout
            case .cancelled, .userCancelledAuthentication: throw FinanceFailure.denied
            default: throw FinanceFailure.network
            }
        }
        try Task.checkCancellation()
        guard http.url == request.url else { throw FinanceFailure.invalid }
        switch http.statusCode {
        case 401: throw FinanceFailure.expired
        case 403, 404: throw FinanceFailure.denied
        default: break
        }
        let json = try? JSONSerialization.jsonObject(with: data) as? Object
        let reply = Reply(http: http, json: json ?? [:])
        if http.statusCode == 400, reply.error == "account.desktop.exchange.invalid_grant" {
            throw FinanceFailure.expired
        }
        return reply
    }

    private struct Reply {
        let http: HTTPURLResponse
        let json: Object

        func envelope(success: Bool) -> Bool {
            guard json.count == 4, json["page"] is NSNull, let flag = json["success"] as? NSNumber,
                  CFGetTypeID(flag) == CFBooleanGetTypeID(), flag.boolValue == success else { return false }
            return true
        }

        func result() throws -> Any {
            guard http.statusCode == 200, envelope(success: true), json["error"] is NSNull,
                  let data = json["data"] else { throw FinanceFailure.invalid }
            return data
        }

        var error: String? {
            guard envelope(success: false), json["data"] is NSNull, let details = json["error"] as? Object
            else { return nil }
            return details["code"] as? String
        }

        func date(_ field: String) -> Date? {
            guard let text = http.value(forHTTPHeaderField: field) else { return nil }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
            return formatter.date(from: text)
        }

        var backoff: FinanceBackoff {
            let field = http.value(forHTTPHeaderField: "Retry-After")
            let seconds = field.flatMap(Int.init) ?? (json["error"] as? Object)?["retry_after_seconds"] as? Int
            let wait = date("Retry-After")?.timeIntervalSince(date("Date") ?? Date()) ?? Double(seconds ?? 1)
            return FinanceBackoff(seconds: max(1, wait))
        }
    }

    private static func validBearer(_ value: String) -> Bool {
        value.wholeMatch(of: #/[a-zA-Z0-9._~+\/-]+=*/#) != nil
    }

    private func timestamp(_ value: Any?) -> Date? {
        guard let text = value as? String,
              text.wholeMatch(of: #/[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?(Z|[+-][0-9]{2}:[0-9]{2})/#) != nil
        else { return nil }
        return try? Date(text, strategy: .iso8601)
    }

    private func identity(_ value: Any) throws -> (id: String, email: String) {
        let fields = ["account_id", "email", "display_name", "status", "account_type", "is_admin", "created_at"]
        guard let account = value as? Object, account.keys.allSatisfy(fields.contains),
              let id = account["account_id"] as? String, id.wholeMatch(of: #/[0-9]+/#) != nil,
              let email = account["email"] as? String,
              email.wholeMatch(of: #/[^\s@\p{C}]+@[^\s@\p{C}.]+(\.[^\s@\p{C}.]+)+/#) != nil,
              account["status"] as? String == "active", account["account_type"] as? String == "registered",
              timestamp(account["created_at"]) != nil,
              account["display_name"].map({ $0 is String || $0 is NSNull }) ?? true,
              account["is_admin"].map({ CFGetTypeID($0 as CFTypeRef) == CFBooleanGetTypeID() }) ?? true
        else { throw FinanceFailure.invalid }
        return (id, email)
    }

    private func grant(_ reply: Reply) throws -> FinanceGrant {
        guard let data = try reply.result() as? Object, data.count == 9,
              let account = data["account"], data["token_type"] as? String == "bearer",
              let access = data["access_token"] as? String, Self.validBearer(access),
              let refresh = data["refresh_token"] as? String, Self.validSecret(refresh),
              let id = data["session_id"] as? String, UUID(uuidString: id) != nil,
              data["scopes"] as? [String] == ["account.me.read"],
              let lifetime = data["expires_in"] as? Int, (1...900).contains(lifetime),
              CFGetTypeID(data["expires_in"] as CFTypeRef) != CFBooleanGetTypeID(),
              let accessEnd = timestamp(data["access_expires_at"]),
              let sessionEnd = timestamp(data["session_expires_at"]), accessEnd <= sessionEnd
        else { throw FinanceFailure.invalid }
        let issued = accessEnd.addingTimeInterval(-Double(lifetime))
        // HTTP Date is truncated to seconds. Trust its bucket only if it
        // covers the estimated issuance. The engine applies the final 1s bound.
        let date = reply.date("Date") ?? issued
        let server = issued < date.addingTimeInterval(1) ? date : issued
        guard accessEnd > server, accessEnd.timeIntervalSince(server) < 901,
              sessionEnd.timeIntervalSince(server) < 2_592_001 else { throw FinanceFailure.invalid }
        return FinanceGrant(accountID: try identity(account).id, sessionID: id, sessionExpiresAt: sessionEnd,
                            refreshToken: refresh, accessToken: access, expiresIn: lifetime,
                            accessExpiresAt: accessEnd, serverDate: server)
    }
}

// Each leg gets a fresh connection pool and a one-shot body. Never supply a replay
// stream, accept a redirect, or let a credential challenge select stored credentials.
private final class FinanceHTTP: NSObject, URLSessionTaskDelegate {
    static func send(_ original: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForResource = original.timeoutInterval
        let session = URLSession(configuration: config, delegate: FinanceHTTP(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = original
        if let body = request.httpBody {
            request.httpBodyStream = InputStream(data: body)
            request.setValue(String(body.count), forHTTPHeaderField: "Content-Length")
        }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw FinanceFailure.invalid }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 65536 else { throw FinanceFailure.invalid }
            data.append(byte)
        }
        return (data, http)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, needNewBodyStream completion: @escaping (InputStream?) -> Void) {
        completion(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        completionHandler(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
                          ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
}
