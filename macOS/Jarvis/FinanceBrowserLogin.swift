import AppKit
import CryptoKit
import Network
import Security

struct FinanceBrowserLogin: FinanceBrowser {
    typealias Open = @MainActor @Sendable (URL) -> Bool
    private let config: FinanceConfig
    private let timeout: Duration
    private let open: Open

    init(config: FinanceConfig, timeout: Duration = .seconds(300),
         open: @escaping Open = { NSWorkspace.shared.open($0) }) {
        self.config = config
        self.timeout = timeout
        self.open = open
    }

    @MainActor
    func authorize(jkt: String) async throws -> FinanceAuthorization {
        try Task.checkCancellation()
        guard FinanceAuthClient.validSecret(jkt) else { throw FinanceFailure.invalid }
        let attempt = try Attempt(config: config, jkt: jkt, deadline: .now + timeout)
        return try await withTaskCancellationHandler {
            try await attempt.start(open)
        } onCancel: {
            Task { @MainActor in attempt.finish(.failure(CancellationError())) }
        }
    }

    enum Callback: Equatable {
        case denied
        case authorized(String)
    }

    // The browser sends the registered path and unreserved Base64URL characters verbatim.
    static func callback(_ request: String, peer: NWEndpoint, host: String, path: String,
                         state: String) -> Callback? {
        guard case let .hostPort(.ipv4(address), _) = peer,
              address.rawValue == IPv4Address.loopback.rawValue else { return nil }
        let lines = request.components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ", omittingEmptySubsequences: false)
        guard first.count == 3, first[0] == "GET", first[2] == "HTTP/1.1",
              first[1].hasPrefix(path + "?") else { return nil }
        var foundHost = false
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex,
                  line[..<colon].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "!#$%&'*+-.^_`|~".contains($0)) }),
                  !line.contains("\r"), !line.contains("\n") else { return nil }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch line[..<colon].lowercased() {
            case "host":
                guard !foundHost, value == host else { return nil }
                foundHost = true
            case "transfer-encoding": return nil
            case "content-length" where value != "0": return nil
            default: break
            }
        }
        let fields = first[1].dropFirst(path.count + 1).split(separator: "&", omittingEmptySubsequences: false)
        guard foundHost, fields.count == 2,
              let i = fields.firstIndex(of: Substring("state=" + state)) else { return nil }
        let result = fields[1 - i]
        if result == "error=access_denied" { return .denied }
        guard result.hasPrefix("code=") else { return nil }
        let code = String(result.dropFirst(5))
        return FinanceAuthClient.validSecret(code) ? .authorized(code) : nil
    }
}

private extension FinanceBrowserLogin {
    // All completion paths and connections share one isolation domain. Consume a valid
    // callback synchronously, without waiting for the browser to read the reply.
    @MainActor final class Attempt {
        let listener: NWListener
        let config: FinanceConfig
        let jkt: String
        let deadline: ContinuousClock.Instant
        let state: String
        let verifier: String
        var callbackAddress: (host: String, uri: String)?
        var continuation: CheckedContinuation<FinanceAuthorization, Error>?
        var timeout: Task<Void, Never>?
        var clients: [ObjectIdentifier: NWConnection] = [:]

        init(config: FinanceConfig, jkt: String, deadline: ContinuousClock.Instant) throws {
            self.config = config
            self.jkt = jkt
            self.deadline = deadline
            state = try Self.random()
            verifier = try Self.random()
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
            guard let listener = try? NWListener(using: parameters) else { throw FinanceFailure.unavailable }
            self.listener = listener
        }

        static func random() throws -> String {
            var bytes = [UInt8](repeating: 0, count: 32)
            guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess
            else { throw FinanceFailure.unavailable }
            return encode(Data(bytes))
        }

        static func encode(_ bytes: Data) -> String {
            bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        }

        func start(_ open: @escaping Open) async throws -> FinanceAuthorization {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { waiter in
                continuation = waiter
                timeout = Task { [weak self, deadline] in
                    try? await Task.sleep(until: deadline, clock: .continuous)
                    if !Task.isCancelled { self?.finish(.failure(FinanceFailure.timeout)) }
                }
                listener.newConnectionHandler = { [weak self] client in
                    Task { @MainActor [client] in
                        guard let self, self.callbackAddress != nil, self.continuation != nil, self.clients.count < 16
                        else { client.cancel(); return }
                        self.clients[ObjectIdentifier(client)] = client
                        client.start(queue: .main)
                        self.receive(client, Data())
                        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self, weak client] in
                            guard let client else { return }
                            self?.clients.removeValue(forKey: ObjectIdentifier(client))
                            client.cancel()
                        }
                    }
                }
                listener.stateUpdateHandler = { [weak self] status in
                    Task { @MainActor in
                        switch status {
                        case .ready: self?.ready(open)
                        case .failed, .cancelled: self?.finish(.failure(FinanceFailure.unavailable))
                        default: break
                        }
                    }
                }
                listener.start(queue: .main)
            }
        }

        func ready(_ open: Open) {
            guard continuation != nil, callbackAddress == nil else { return }
            guard ContinuousClock.now < deadline else { finish(.failure(FinanceFailure.timeout)); return }
            guard let port = listener.port,
                  var url = URLComponents(string: FinanceConfig.origin + config.authorizationPath)
            else { finish(.failure(FinanceFailure.unavailable)); return }
            let host = "127.0.0.1:\(port.rawValue)"
            let uri = "http://" + host + config.callbackPath
            callbackAddress = (host, uri)
            let challenge = Self.encode(Data(SHA256.hash(data: Data(verifier.utf8))))
            url.queryItems = [
                URLQueryItem(name: "client_id", value: config.clientID),
                URLQueryItem(name: "response_type", value: "code"),
                URLQueryItem(name: "redirect_uri", value: uri),
                URLQueryItem(name: "state", value: state),
                URLQueryItem(name: "code_challenge", value: challenge),
                URLQueryItem(name: "code_challenge_method", value: "S256"),
                URLQueryItem(name: "dpop_jkt", value: jkt)
            ]
            guard let target = url.url, open(target) else { finish(.failure(FinanceFailure.unavailable)); return }
        }

        func receive(_ client: NWConnection, _ prefix: Data) {
            client.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] bytes, _, done, error in
                Task { @MainActor in
                    let id = ObjectIdentifier(client)
                    guard let self, self.clients[id] != nil, let address = self.callbackAddress else { client.cancel(); return }
                    var data = prefix
                    if let bytes { data.append(bytes) }
                    guard let end = data.range(of: Data("\r\n\r\n".utf8)), data.count <= 16384,
                          let head = String(data: data[..<end.lowerBound], encoding: .ascii) else {
                        if !done, error == nil, data.count < 16384 { self.receive(client, data) }
                        else { self.clients[id] = nil; client.cancel() }
                        return
                    }
                    self.clients[id] = nil
                    guard ContinuousClock.now < self.deadline,
                          let result = callback(head, peer: client.endpoint, host: address.host,
                                                path: self.config.callbackPath, state: self.state) else {
                        self.reply(client, accepted: false)
                        return
                    }
                    self.reply(client, accepted: true)
                    switch result {
                    case .denied: self.finish(.failure(FinanceFailure.denied))
                    case .authorized(let code):
                        self.finish(.success(FinanceAuthorization(code: code, verifier: self.verifier,
                            redirectURI: address.uri)))
                    }
                }
            }
        }

        func reply(_ client: NWConnection, accepted: Bool) {
            let status = accepted ? "200 OK" : "400 Bad Request"
            let body = accepted ? "请返回 MemoraX Work 查看登录结果。 Return to MemoraX Work." : "Invalid callback"
            let response = "HTTP/1.1 \(status)\r\nContent-Type: text/plain; charset=utf-8\r\n" +
                "Cache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n" +
                "Content-Length: \(body.utf8.count)\r\n\r\n" + body
            client.send(content: Data(response.utf8), completion: .contentProcessed { _ in client.cancel() })
        }

        func finish(_ result: Result<FinanceAuthorization, Error>) {
            guard let waiter = continuation else { return }
            continuation = nil
            timeout?.cancel()
            listener.cancel()
            for client in clients.values { client.cancel() }
            clients.removeAll()
            waiter.resume(with: result)
        }
    }
}
