import CryptoKit
import Foundation
import Network

enum FinanceTransportChecks {
    private static let config = FinanceConfig(clientID: "synthetic-client", callbackPath: "/synthetic/callback")
    private static let secret = String(repeating: "a", count: 43)
    private static let nonce = String(repeating: "n", count: 43)
    private static let ref = "synthetic-device"
    private static let id = "9030000000000000001"
    private static let email = "synthetic-email@example.invalid"
    private static let base = FinanceConfig.origin + "/account/api/v1/auth/"

    private static func callbackChecks() async throws -> FinanceAuthorization {
        let peer = NWEndpoint.hostPort(host: .ipv4(.loopback), port: 34567)
        let host = "127.0.0.1:12345"
        let path = config.callbackPath
        let line = "GET \(path)?code=\(secret)&state=\(nonce) HTTP/1.1\r\nHost: \(host)"
        func parse(_ head: String, _ source: NWEndpoint = peer) -> FinanceBrowserLogin.Callback? {
            FinanceBrowserLogin.callback(head, peer: source, host: host, path: path, state: nonce)
        }
        guard parse(line) == .authorized(secret),
              parse(line, .hostPort(host: "192.0.2.1", port: 12345)) == nil,
              parse(line.replacingOccurrences(of: "code=" + secret, with: "error=access_denied")) == .denied
        else { throw FinanceFailure.invalid }
        for (from, to) in [("GET", "POST"), (path, "/wrong"), (host, "127.0.0.1:54321"),
                           (host, "localhost:12345"), (host, host + "\r\nhOSt: " + host),
                           (host, host + "\r\nTransfer-Encoding: chunked"), (host, host + "\r\nContent-Length: 1"),
                           (nonce, secret), (nonce, nonce + "&state=" + nonce), (secret, secret + "&code=" + secret),
                           (secret, secret + "="), ("code=" + secret, "error=other")] {
            guard parse(line.replacingOccurrences(of: from, with: to)) == nil else { throw FinanceFailure.invalid }
        }

        let (urls, stream) = AsyncStream.makeStream(of: URL.self)
        let browser = FinanceBrowserLogin(config: config, timeout: .seconds(6)) { url in
            stream.yield(url)
            return true
        }
        let task = Task {
            defer { stream.finish() }
            return try await browser.authorize(jkt: secret)
        }
        defer { task.cancel() }
        var iterator = urls.makeAsyncIterator()
        guard let url = await iterator.next(),
              url.absoluteString.hasPrefix(FinanceConfig.origin + config.authorizationPath + "?"),
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems, items.count == 7
        else { throw FinanceFailure.unavailable }
        func field(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard let redirect = field("redirect_uri"), let state = field("state"),
              field("client_id") == config.clientID, field("response_type") == "code",
              field("code_challenge_method") == "S256", field("dpop_jkt") == secret,
              FinanceAuthClient.validSecret(state), redirect.hasPrefix("http://127.0.0.1:"),
              redirect.hasSuffix(config.callbackPath) else { throw FinanceFailure.invalid }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        func send(_ value: String) async throws -> Int {
            let target = URL(string: redirect + "?code=" + secret + "&state=" + value)!
            let (body, response) = try await session.data(for: URLRequest(url: target, timeoutInterval: 2))
            guard let http = response as? HTTPURLResponse,
                  http.value(forHTTPHeaderField: "Cache-Control") == "no-store",
                  !String(decoding: body, as: UTF8.self).contains(secret),
                  !String(decoding: body, as: UTF8.self).contains(state) else { throw FinanceFailure.invalid }
            return http.statusCode
        }
        guard try await send("invalid") == 400, try await send(state) == 200 else { throw FinanceFailure.invalid }
        let auth = try await task.value
        let digest = Data(SHA256.hash(data: Data(auth.verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").dropLast()
        guard auth.redirectURI == redirect, auth.code == secret, auth.verifier != state,
              FinanceAuthClient.validSecret(auth.verifier), field("code_challenge") == String(digest)
        else { throw FinanceFailure.invalid }
        do {
            guard try await send(state) != 200 else { throw FinanceFailure.invalid }
        } catch is URLError {}

        do {
            _ = try await FinanceBrowserLogin(config: config, timeout: .milliseconds(100)) { _ in true }
                .authorize(jkt: secret)
            throw FinanceFailure.invalid
        } catch FinanceFailure.timeout {}
        let (signal, continuation) = AsyncStream.makeStream(of: Bool.self)
        let cancelled = Task {
            defer { continuation.finish() }
            return try await FinanceBrowserLogin(config: config, timeout: .seconds(3)) { _ in
                continuation.yield(true)
                return true
            }.authorize(jkt: secret)
        }
        for await _ in signal { cancelled.cancel() }
        do { _ = try await cancelled.value; throw FinanceFailure.invalid } catch is CancellationError {}
        return auth
    }

    private struct Keys: FinanceKeys {
        func proof(ref: String, url: URL, nonce: String?) throws -> String {
            guard ref == FinanceTransportChecks.ref, nonce == nil || nonce == FinanceTransportChecks.nonce,
                  ["token", "logout"].contains(url.lastPathComponent),
                  url.absoluteString == base + "desktop/" + url.lastPathComponent else { throw FinanceFailure.invalid }
            return url.lastPathComponent + (nonce == nil ? "-P1" : "-P2")
        }
        func create(ref: String) throws -> String { throw FinanceFailure.storage }
        func read(ref: String) throws -> Data? { throw FinanceFailure.storage }
        func put(_ data: Data, ref: String) throws { throw FinanceFailure.storage }
        func remove(ref: String) throws { throw FinanceFailure.storage }
        func dropKey(ref: String) throws { throw FinanceFailure.storage }
    }

    private static let account = """
        {"account_id":"\(id)","email":"\(email)","status":"active","account_type":"registered",
         "created_at":"2026-01-01T00:00:00.001Z","is_admin":true}
        """
    private static let token = """
        {"account":\(account),"token_type":"bearer","access_token":"synthetic.access","refresh_token":"\(nonce)",
         "session_id":"00000000-0000-4000-8000-000000000001","access_expires_at":"2026-10-01T06:14:59.999Z",
         "expires_in":899,"session_expires_at":"2026-10-31T06:00:00Z","scopes":["account.me.read"]}
        """
    private static let challenge = """
        {"success":false,"data":null,"error":{"code":"account.desktop.dpop.use_dpop_nonce","message":"challenge"},"page":null}
        """
    private static func success(_ data: String) -> String {
        #"{"success":true,"data":\#(data),"error":null,"page":null}"#
    }

    private struct Response: Sendable {
        let status: Int
        let body: String
        let headers: [String: String]
        init(_ status: Int, _ body: String, _ headers: [String: String] = [:]) {
            self.status = status
            self.body = body
            self.headers = headers
        }
        static let first = Response(400, challenge, ["DPoP-Nonce": nonce])
        static let grant = Response(200, success(token), ["Date": "Thu, 01 Oct 2026 06:00:00 GMT"])
    }

    private actor Wire {
        let responses: [Response]
        var requests: [URLRequest] = []
        var staged = false
        init(_ responses: [Response]) { self.responses = responses }
        func stage() { staged = true }
        func send(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
            requests.append(request)
            precondition(requests.count <= responses.count, "unexpected HTTP retry")
            let response = responses[requests.count - 1]
            precondition(!request.httpShouldHandleCookies && request.value(forHTTPHeaderField: "Cookie") == nil)
            if request.httpMethod == "POST" {
                let operation = request.url!.lastPathComponent
                let round = requests.count % 2 == 1 ? 1 : 2
                precondition(request.value(forHTTPHeaderField: "DPoP") == operation + "-P\(round)")
                precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
                if round == 2 {
                    precondition(requests[requests.count - 2].httpBody == request.httpBody)
                    if requests.count == 4 { precondition(staged) }
                }
            }
            return (Data(response.body.utf8), HTTPURLResponse(url: request.url!, statusCode: response.status,
                       httpVersion: "HTTP/1.1", headerFields: response.headers)!)
        }
        nonisolated var client: FinanceAuthClient {
            FinanceAuthClient(config: config, keys: Keys()) { try await self.send($0) }
        }
    }

    static func run() async throws {
        let auth = try await callbackChecks()
        let wire = Wire([.first, .grant, .first, .grant, .first, Response(200, success("null")),
                         Response(200, success(account))])
        let client = wire.client
        let grant = try await client.exchange(auth, ref: ref)
        guard grant.accountID == id, grant.expiresIn == 899,
              grant.sessionExpiresAt.timeIntervalSince(grant.serverDate) == 2_592_000,
              abs(grant.accessExpiresAt.timeIntervalSince(grant.serverDate) - 899.999) < 0.001
        else { throw FinanceFailure.invalid }
        for headers in [[:], ["Date": "Thu, 01 Oct 2026 05:59:59 GMT"]] {
            let stale = Wire([.first, Response(200, success(token), headers)])
            let fallback = try await stale.client.exchange(auth, ref: ref)
            guard fallback.serverDate == grant.accessExpiresAt.addingTimeInterval(-899)
            else { throw FinanceFailure.invalid }
        }
        _ = try await client.refresh(secret, ref: ref, beforeP1: {}) { await wire.stage() }
        try await client.logout(nonce, ref: ref)
        guard try await client.me(accessToken: grant.accessToken, accountID: id) == email
        else { throw FinanceFailure.invalid }
        let requests = await wire.requests
        let me = requests[6]
        guard me.httpMethod == "GET", me.url?.absoluteString == base + "me",
              me.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic.access",
              me.value(forHTTPHeaderField: "DPoP") == nil, me.value(forHTTPHeaderField: "If-None-Match") == nil,
              me.value(forHTTPHeaderField: "Cache-Control") == "no-cache, no-store" else { throw FinanceFailure.invalid }
        for (index, expected) in [
            ["grant_type": "authorization_code", "code": auth.code, "code_verifier": auth.verifier,
             "redirect_uri": auth.redirectURI, "client_id": config.clientID],
            ["grant_type": "refresh_token", "refresh_token": secret, "client_id": config.clientID],
            ["refresh_token": nonce, "client_id": config.clientID]
        ].enumerated() {
            let request = requests[index * 2]
            guard request.url?.absoluteString == base + "desktop/" + (index == 2 ? "logout" : "token"),
                  try JSONDecoder().decode([String: String].self, from: request.httpBody!) == expected
            else { throw FinanceFailure.invalid }
        }

        let malformed = [("account.me.read", "admin"), ("899", "901"), ("899", "true"),
                         ("registered", "anonymous"), ("active", "disabled"), ("bearer", "other"),
                         ("success\":true", "success\":1"), ("page\":null", "page\":{}"),
                         ("2026-10-31", "2026-09-30"), ("2026-10-31", "2026-11-01")]
        let rejections: [[Response]] = [
            [Response(400, challenge)], [Response(400, challenge, ["DPoP-Nonce": nonce + ", " + nonce])],
            [Response(400, "{}", ["DPoP-Nonce": nonce])], [Response(302, challenge, ["DPoP-Nonce": nonce])],
            [.grant], [.first, .first]
        ] + malformed.map { pair in
            [.first, Response(200, success(token).replacingOccurrences(of: pair.0, with: pair.1))]
        }
        for bad in rejections {
            let invalid = Wire(bad)
            do { _ = try await invalid.client.exchange(auth, ref: ref); throw FinanceFailure.storage }
            catch FinanceFailure.invalid {}
            guard await invalid.requests.count == bad.count else { throw FinanceFailure.invalid }
        }
        let blocked = Wire([.first])
        do {
            _ = try await blocked.client.refresh(secret, ref: ref, beforeP1: {}) { throw FinanceFailure.storage }
            throw FinanceFailure.invalid
        } catch FinanceFailure.storage {}
        do {
            try await Wire([.first, .grant]).client.logout(nonce, ref: ref)
            throw FinanceFailure.storage
        } catch FinanceFailure.invalid {}
        do {
            _ = try await Wire([.first, .grant]).client.refresh(nonce, ref: ref, beforeP1: {}) {}
            throw FinanceFailure.storage
        } catch FinanceFailure.invalid {}
        for (response, expected) in [(Response(304, success(account)), FinanceFailure.invalid),
                                     (Response(200, success(account.replacingOccurrences(of: id, with: "99"))), .denied),
                                     (Response(200, success(account.replacingOccurrences(of: email, with: " "))), .invalid),
                                     (Response(401, ""), .expired), (Response(403, ""), .denied)] {
            do { _ = try await Wire([response]).client.me(accessToken: grant.accessToken, accountID: id)
                throw FinanceFailure.storage
            } catch let e as FinanceFailure where e == expected {}
        }
        for status in [429, 503] {
            let retry = Wire([Response(status, "", ["Retry-After": "30"])])
            do { _ = try await retry.client.me(accessToken: grant.accessToken, accountID: id)
                throw FinanceFailure.invalid
            } catch let e as FinanceBackoff where e.seconds == 30 {}
        }
        for code: URLError.Code in [.cannotFindHost, .dnsLookupFailed, .cannotConnectToHost,
                                    .notConnectedToInternet, .networkConnectionLost, .timedOut] {
            let offline = FinanceAuthClient(config: config, keys: Keys()) { _ in throw URLError(code) }
            do {
                _ = try await offline.refresh(secret, ref: ref, beforeP1: {}) { preconditionFailure("P2 after connection failure") }
                throw FinanceFailure.storage
            } catch is FinanceNotConnected where code != .networkConnectionLost && code != .timedOut {
            } catch FinanceFailure.network where code == .networkConnectionLost {
            } catch FinanceFailure.timeout where code == .timedOut {}
        }
        print("PASS Finance loopback, cancellation, timeout, PKCE, two-leg grants, identity and logout")
    }
}
