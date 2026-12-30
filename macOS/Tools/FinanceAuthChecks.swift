import Foundation

// Only touched by the engine, or between completed operations in this test.
private final class Fixture: FinanceKeys, FinanceTransport, FinanceBrowser, @unchecked Sendable {
    let config = FinanceConfig(clientID: "fixture", callbackPath: "/test")
    var date = Date(timeIntervalSince1970: 1_800_000_000)
    lazy var expiry = date.addingTimeInterval(30 * 86400)
    var items: [String: Data] = [:]
    var refs = Set<String>()
    var account = "101"
    var locked = false, offline = false, failLogout = false, dropReply = false, holdOpen = false
    var failWrite: FinanceCredential.Phase?
    var meDelay: TimeInterval = 0
    var meFailure: Error?
    var limit = false, expireOnWrite = false, lockAfterChallenge = false
    var logins = 0, p1 = 0, p2 = 0, queries = 0, logouts = 0
    var ttl = 900
    var root = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(UUID().uuidString)
    var clock: FinanceClock { FinanceClock { self.date } }
    func engine() -> FinanceEngine {
        FinanceEngine(config: config, keys: self, browser: self, api: self, clock: clock, root: root)
    }
    func create(ref: String) throws -> String { refs.insert(ref); return "public" }
    func proof(ref: String, url: URL, nonce: String?) throws -> String { throw FinanceFailure.invalid }
    func read(ref: String) throws -> Data? {
        if locked { throw FinanceFailure.locked }
        return items[ref]
    }
    func put(_ data: Data, ref: String) throws {
        let record = try JSONDecoder().decode(FinanceCredential.self, from: data)
        if failWrite == record.phase { throw FinanceFailure.storage }
        if expireOnWrite && record.phase == .p1Only { date = expiry }
        items[ref] = data
    }
    func remove(ref: String) throws {
        if locked { throw FinanceFailure.locked }
        items[ref] = nil
    }
    func dropKey(ref: String) throws { refs.remove(ref) }

    func authorize(jkt: String) async throws -> FinanceAuthorization {
        if holdOpen { try? await Task.sleep(for: .seconds(1)) }
        return FinanceAuthorization(code: "code", verifier: "proof", redirectURI: "loopback")
    }

    func issue() -> FinanceGrant {
        FinanceGrant(accountID: account, sessionID: "one-session", sessionExpiresAt: expiry,
                     refreshToken: "refresh-\(account)-\(p2)", accessToken: "one-bearer",
                     expiresIn: ttl, accessExpiresAt: min(date.addingTimeInterval(Double(ttl)), expiry),
                     serverDate: date)
    }
    func exchange(_ authorization: FinanceAuthorization, ref: String) async throws -> FinanceGrant {
        logins += 1
        return issue()
    }
    func refresh(_ token: String, ref: String, beforeP1: @escaping @Sendable () async throws -> Void,
                 beforeP2: @escaping @Sendable () async throws -> Void) async throws -> FinanceGrant {
        try await beforeP1()
        if offline { throw FinanceNotConnected() }
        guard let data = items[ref], refs.contains(ref),
              try JSONDecoder().decode(FinanceCredential.self, from: data).phase == .p1Only,
              token == "refresh-\(account)-\(p2)" else { throw FinanceFailure.invalid }
        p1 += 1
        if lockAfterChallenge { throw FinanceFailure.locked }
        if limit { throw FinanceBackoff(seconds: 5) }
        try await beforeP2()
        guard let next = items[ref], try JSONDecoder().decode(FinanceCredential.self, from: next).phase == .p2Pending
        else { throw FinanceFailure.invalid }
        p2 += 1
        if dropReply { throw FinanceFailure.timeout }
        return issue()
    }
    func me(accessToken: String, accountID: String) async throws -> String {
        queries += 1
        date.addTimeInterval(meDelay)
        if let meFailure { throw meFailure }
        return accountID + "@example.invalid"
    }
    func logout(_ token: String, ref: String) async throws {
        logouts += 1
        guard refs.contains(ref), token == "refresh-\(account)-\(p2)", !failLogout else { throw FinanceFailure.network }
    }
}

@main @MainActor enum FinanceAuthChecks {
    private static let alice = FinanceLoginState.signedIn("101@example.invalid")
    private static func expect(_ value: Bool, _ line: UInt = #line) throws {
        if !value {
            print("Finance check failed on line \(line)")
            throw FinanceFailure.invalid
        }
    }

    private static func wait(_ session: FinanceSession, _ expected: FinanceLoginState, _ line: UInt = #line) async throws {
        for _ in 0..<500 {
            if session.state == expected { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        try expect(false, line)
    }

    private static func run(_ engine: FinanceEngine, _ operation: FinanceRetry) async -> FinanceLoginState {
        await engine.run(operation, verifying: {}).state
    }

    private static func guestChecks() async throws {
        let unconfigured = FinanceSession(engine: nil, clock: .live())
        unconfigured.restore()
        try expect(!unconfigured.signInAvailable)
        unconfigured.enterGuest()
        try expect(unconfigured.state == .guest)
        unconfigured.logout()
        try expect(unconfigured.state == .failed(.configuration, .login))

        let f = Fixture()
        let session = FinanceSession(engine: f.engine(), clock: f.clock)
        session.restore()
        try await wait(session, .signedOut)
        session.enterGuest()
        session.restore()
        session.checkDeadline()
        try expect(session.state == .guest && f.refs.isEmpty && f.items.isEmpty)
        session.logout()
        try expect(session.state == .signedOut && f.logins == 0 && f.queries == 0 && f.logouts == 0 && f.p1 == 0)
        session.enterGuest()
        session.login()
        session.enterGuest()
        try await wait(session, alice)
        session.enterGuest()
        try expect(session.state == alice && f.logins == 1)
        session.logout()
        try await wait(session, .signedOut)

        let offline = Fixture()
        try expect(await run(offline.engine(), .login) == alice)
        offline.offline = true
        let returning = FinanceSession(engine: offline.engine(), clock: offline.clock)
        returning.restore()
        try await wait(returning, .failed(.network, .restore))
        let saved = offline.items
        returning.enterGuest()
        returning.logout()
        try expect(returning.state == .failed(.network, .restore) && offline.items == saved && offline.logouts == 0)
        returning.enterGuest()
        offline.offline = false
        returning.login()
        try await wait(returning, alice)
        try expect(offline.logins == 1 && offline.p2 == 1)
        print("PASS guest access without credentials, guest exit, sign-in and offline restore")
    }

    private static func sessionChecks() async throws {
        let f = Fixture()
        let session = FinanceSession(engine: f.engine(), clock: f.clock)
        session.restore()
        try await wait(session, .signedOut)
        f.holdOpen = true
        session.login()
        try await Task.sleep(for: .milliseconds(25))
        session.cancel()
        try await wait(session, .signedOut)
        try expect(f.logins == 0 && f.refs.isEmpty)
        f.holdOpen = false
        f.meFailure = FinanceBackoff(seconds: 4)
        for _ in 0..<20 { session.login() }
        try await wait(session, .failed(.rateLimited, .verify))
        try expect(f.logins == 1 && f.queries == 1 && f.items.isEmpty)
        f.meFailure = nil
        session.retry()
        try await wait(session, .failed(.rateLimited, .verify))
        try expect(f.queries == 1)
        f.date.addTimeInterval(5)
        session.retry()
        try await wait(session, alice)
        try expect(f.queries == 2 && f.logins == 1)
        f.date.addTimeInterval(29 * 86400)
        session.checkDeadline()
        try expect(session.state == alice && f.p1 == 0)
        session.logout()
        try await wait(session, .signedOut)
        try expect(f.items.isEmpty && f.logouts == 1)
        f.account = "202"
        session.login()
        try await wait(session, .signedIn("202@example.invalid"))
        f.date = f.expiry
        session.checkDeadline()
        try await wait(session, .failed(.expired, .login))
        try expect(f.items.isEmpty && f.p1 == 0)
    }

    private static func restoreChecks() async throws {
        let f = Fixture()
        try expect(await run(f.engine(), .login) == alice)
        let file = FinanceStorage(config: f.config, keys: f, root: f.root).directory.appendingPathComponent("state.json")
        let text = try String(contentsOf: file, encoding: .utf8)
        for marker in ["refresh-", "one-bearer", "one-session", "example.invalid"] {
            try expect(!text.contains(marker))
        }
        f.locked = true
        try expect(await run(f.engine(), .restore) == .failed(.locked, .restore))
        f.locked = false
        f.offline = true
        try expect(await run(f.engine(), .restore) == .failed(.network, .restore))
        f.offline = false
        f.limit = true
        try expect(await run(f.engine(), .restore) == .failed(.rateLimited, .restore))
        f.limit = false
        try expect(await run(f.engine(), .restore) == .failed(.rateLimited, .restore))
        try expect(f.p1 == 1)
        f.date.addTimeInterval(6)
        let session = FinanceSession(engine: f.engine(), clock: f.clock)
        f.meFailure = FinanceFailure.network
        for _ in 0..<20 { session.restore() }
        try await wait(session, .failed(.network, .restore))
        session.cancel()
        try expect(session.state == .failed(.network, .restore))
        try expect(f.p1 == 2 && f.p2 == 1)
        let saved = try JSONDecoder().decode(FinanceCredential.self, from: f.items.values.first!)
        try expect(saved.generation == 1 && saved.phase == .ready && saved.token == "refresh-101-1")
        f.meFailure = nil
        session.retry()
        try await wait(session, alice)
        try expect(f.p2 == 1)
        f.failLogout = true
        session.logout()
        try await wait(session, .failed(.remoteLogout, .login))
        try expect(f.items.isEmpty && f.refs.isEmpty)
    }

    private static func failureChecks() async throws {
        for phase in [FinanceCredential.Phase.ready, .p1Only, .p2Pending] {
            let f = Fixture()
            try expect(await run(f.engine(), .login) == alice)
            f.failWrite = phase
            let result = await run(f.engine(), .restore)
            try expect(result != alice && f.p1 == (phase == .p1Only ? 0 : 1) && f.p2 == (phase == .ready ? 1 : 0))
            if phase == .ready {
                try expect(await run(f.engine(), .restore) == .signedOut && f.p1 == 1)
            }
        }
        let lost = Fixture()
        try expect(await run(lost.engine(), .login) == alice)
        lost.dropReply = true
        try expect(await run(lost.engine(), .restore) == .failed(.expired, .login))
        try expect(await run(lost.engine(), .restore) == .signedOut && lost.p1 == 1)
        let expired = Fixture()
        try expect(await run(expired.engine(), .login) == alice)
        expired.date = expired.expiry.addingTimeInterval(-180)
        try expect(await run(expired.engine(), .restore) == alice)
        expired.date = expired.expiry.addingTimeInterval(-1)
        try expect(await run(expired.engine(), .restore) == .failed(.expired, .login) && expired.p1 == 1)
        for ttl in [1, 30, 60, 900, 901] {
            let f = Fixture()
            f.ttl = ttl
            try expect(await run(f.engine(), .login) == (ttl <= 900 ? alice : .failed(.invalid, .login)))
        }
        let rejected = Fixture()
        rejected.meFailure = FinanceFailure.denied
        try expect(await run(rejected.engine(), .login) == .failed(.denied, .login))
        try expect(rejected.items.isEmpty && rejected.refs.isEmpty)
    }

    private static func persistenceChecks() async throws {
        let deadline = Fixture()
        try expect(await run(deadline.engine(), .login) == alice)
        deadline.expireOnWrite = true
        try expect(await run(deadline.engine(), .restore) == .failed(.expired, .login))
        try expect(deadline.p1 == 0)

        let challenge = Fixture()
        try expect(await run(challenge.engine(), .login) == alice)
        challenge.lockAfterChallenge = true
        try expect(await run(challenge.engine(), .restore) == .failed(.expired, .login))
        try expect(await run(challenge.engine(), .restore) == .signedOut && challenge.p1 == 1)

        let slow = Fixture()
        try expect(await run(slow.engine(), .login) == alice)
        slow.ttl = 1
        slow.meDelay = 2
        try expect(await run(slow.engine(), .restore) == .failed(.timeout, .restore))
        try expect(!slow.items.isEmpty && slow.p2 == 1)
        slow.meDelay = 0
        slow.ttl = 900
        try expect(await run(slow.engine(), .restore) == alice && slow.p2 == 2)

        let interrupted = Fixture()
        try expect(await run(interrupted.engine(), .login) == alice)
        let ref = interrupted.items.keys.first!
        var pending = try JSONDecoder().decode(FinanceCredential.self, from: interrupted.items[ref]!)
        pending.phase = .p2Pending
        interrupted.items[ref] = try JSONEncoder().encode(pending)
        try expect(await run(interrupted.engine(), .restore) == .failed(.expired, .login))
        try expect(interrupted.p1 == 0)

        let persisted = Fixture()
        try expect(await run(persisted.engine(), .login) == alice)
        persisted.meFailure = FinanceFailure.network
        try expect(await run(persisted.engine(), .restore) == .failed(.network, .restore))
        persisted.date.addTimeInterval(901)
        persisted.meFailure = nil
        try expect(await run(persisted.engine(), .restore) == alice && persisted.p2 == 2)

        for locked in [false, true] {
            let f = Fixture()
            let engine = f.engine()
            try expect(await run(engine, .login) == alice)
            let folder = FinanceStorage(config: f.config, keys: f, root: f.root).directory
            let backup = f.root.appendingPathComponent("backup")
            // Block the atomic replacement, keeping the old index for a crash simulation.
            try FileManager.default.moveItem(at: folder, to: backup)
            f.locked = locked
            let result = await run(engine, .logout)
            if locked {
                try expect(result == .failed(.localLogout, .logout) && f.logouts == 0 && !f.items.isEmpty)
            } else {
                try expect(result == .signedOut && f.items.isEmpty && f.refs.isEmpty)
            }
            try FileManager.default.moveItem(at: backup, to: folder)
            f.locked = false
            if locked { try expect(await run(engine, .logout) == .signedOut && f.items.isEmpty) }
            try expect(f.logouts == 1)
        }
    }

    private static func configurationChecks() throws {
        func resolve(_ client: String, _ path: String) -> FinanceConfig? {
            FinanceConfig.resolve(["FinanceClientID": client, "FinanceCallbackPath": path])
        }
        try expect(resolve("", "") == nil)
        try expect(resolve("memorax-work-macos", "/other") == nil)
        try expect(resolve("registered", "/custom")?.callbackPath == "/custom")
        let trial = resolve("memorax-work-macos", "/work/callback")
        #if DEBUG
        try expect(trial?.isTrial == true)
        try expect(resolve("registered", "/custom")?.isTrial == false)
        #else
        try expect(trial == nil)
        #endif
    }

    static func main() async throws {
        try configurationChecks()
        try FinanceProofChecks.run()
        try await FinanceTransportChecks.run()
        try await guestChecks()
        try await sessionChecks()
        try await restoreChecks()
        try await failureChecks()
        try await persistenceChecks()
        print("PASS Finance browser, proofs, identity, single-flight rotation, interrupted writes, expiry and logout")
    }
}
