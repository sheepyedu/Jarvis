import Foundation

enum FinanceRetry: Equatable { case login, restore, verify, logout }
enum FinanceLoginState: Equatable {
    case restoring, signedOut, waiting, verifying, signedIn(String), guest, signingOut
    case failed(FinanceFailure, FinanceRetry)

    var canEnterGuest: Bool {
        switch self {
        case .signedOut, .failed(_, .login), .failed(_, .restore): return true
        default: return false
        }
    }
}

struct FinanceClock: Sendable {
    var now: @Sendable () -> Date

    static func live() -> Self {
        let start = Date(), tick = ContinuousClock.now
        return Self {
            let elapsed = tick.duration(to: .now).components
            return max(Date(), start.addingTimeInterval(Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18))
        }
    }
}

// The main actor owns the single in-flight operation. This actor owns all
// credential transitions, including the durable boundary BEFORE proof #2.
actor FinanceEngine {
    struct Result {
        let state: FinanceLoginState
        var deadline: Date?
    }
    private struct Candidate {
        let record: FinanceCredential
        let bearer: String
        let accessEnd: Date
        let deadline: Date
    }
    private let vault: FinanceStorage
    private let browser: any FinanceBrowser
    private let api: any FinanceTransport
    private let clock: FinanceClock
    private var candidate: Candidate?
    private var notBefore = Date.distantPast
    private var session: FinanceCredential?

    init(config: FinanceConfig, keys: any FinanceKeys, browser: any FinanceBrowser,
         api: any FinanceTransport, clock: FinanceClock, root: URL? = nil) {
        self.vault = FinanceStorage(config: config, keys: keys, root: root)
        self.browser = browser
        self.api = api
        self.clock = clock
    }

    private func prepare(_ grant: FinanceGrant, ref: String, start: Date,
                         previous: FinanceCredential? = nil) throws -> Candidate {
        // HTTP Date has whole-second precision. Charge that uncertainty and
        // the full exchange round trip against the local session deadline.
        let life = grant.sessionExpiresAt.timeIntervalSince(grant.serverDate) - 1
        let access = min(Double(grant.expiresIn), grant.accessExpiresAt.timeIntervalSince(grant.serverDate))
        guard life > 0, life <= 30 * 86400, (1...900).contains(grant.expiresIn),
              access > 0, grant.accessExpiresAt <= grant.sessionExpiresAt else { throw FinanceFailure.invalid }
        if let previous {
            guard previous.accountID == grant.accountID, previous.sessionID == grant.sessionID,
                  previous.sessionExpiresAt == grant.sessionExpiresAt,
                  previous.token != grant.refreshToken else { throw FinanceFailure.invalid }
        }
        let deadline = min(vault.active?.deadline ?? .distantFuture, start.addingTimeInterval(min(life, 30 * 86400)))
        let end = min(deadline, start.addingTimeInterval(access))
        guard clock.now() < deadline else { throw FinanceFailure.expired }
        let record = FinanceCredential(ref: ref, accountID: grant.accountID, sessionID: grant.sessionID,
                                       sessionExpiresAt: grant.sessionExpiresAt, scopes: ["account.me.read"],
                                       token: grant.refreshToken, generation: (previous?.generation ?? -1) + 1)
        return Candidate(record: record, bearer: grant.accessToken, accessEnd: end, deadline: deadline)
    }

    func run(_ operation: FinanceRetry, verifying: @Sendable () async -> Void) async -> Result {
        if operation == .logout { return await end(remote: true) }
        do {
            try Task.checkCancellation()
            try vault.acquire()
            switch operation {
            case .login:
                guard clock.now() >= notBefore else { throw FinanceFailure.rateLimited }
                let ref = try vault.reserve()
                let jkt = try vault.keys.create(ref: ref)
                let authorization = try await browser.authorize(jkt: jkt)
                try Task.checkCancellation()
                await verifying()
                let start = clock.now()
                let grant = try await api.exchange(authorization, ref: ref)
                try Task.checkCancellation()
                candidate = try prepare(grant, ref: ref, start: start)
            case .restore:
                guard let active = vault.active else { return Result(state: .signedOut) }
                guard clock.now() < active.deadline else { throw FinanceFailure.expired }
                guard clock.now() >= notBefore else { throw FinanceFailure.rateLimited }
                if clock.now() >= (candidate?.accessEnd ?? .distantPast) {
                    candidate = nil
                    candidate = try await rotate(active)
                }
            case .verify: break
            case .logout: throw FinanceFailure.invalid
            }
            return try await verify()
        } catch {
            if Task.isCancelled { return Result(state: .signedOut) }
            let reason: FinanceFailure = error is FinanceNotConnected ? .network :
                (error as? FinanceFailure) ?? (error is FinanceBackoff ? .rateLimited : .storage)
            if let backoff = error as? FinanceBackoff {
                notBefore = clock.now().addingTimeInterval(backoff.seconds)
            }
            // A saved rotation remains restorable if me is temporarily unavailable.
            // Closing a window must never discard R2 or reset the absolute deadline.
            if operation == .restore, let candidate, clock.now() < candidate.deadline,
               [.network, .timeout, .rateLimited].contains(reason) {
                return Result(state: .failed(reason, .restore), deadline: candidate.deadline)
            }
            if let candidate, clock.now() < candidate.accessEnd,
               [.network, .timeout, .rateLimited].contains(reason) {
                return Result(state: .failed(reason, .verify), deadline: candidate.accessEnd)
            }
            if operation == .restore && candidate == nil &&
                [.locked, .storage, .unavailable, .network, .timeout, .rateLimited].contains(reason) {
                return Result(state: .failed(reason, .restore), deadline: vault.active?.deadline)
            }
            let cleanup = await end(remote: false)
            if cleanup.state != .signedOut { return cleanup }
            return Result(state: .failed(reason, .login))
        }
    }

    private func checkAccess(_ pending: Candidate) throws {
        let now = clock.now()
        guard now < pending.deadline else { throw FinanceFailure.expired }
        // A slow identity response can outlive the bearer. The saved refresh
        // token is still good. Only an actual refusal invalidates it.
        guard now < pending.accessEnd else { throw FinanceFailure.timeout }
    }

    private func verify() async throws -> Result {
        guard let pending = candidate else { throw FinanceFailure.expired }
        try checkAccess(pending)
        guard clock.now() >= notBefore else { throw FinanceFailure.rateLimited }
        try Task.checkCancellation()
        let record = pending.record
        let email = try await api.me(accessToken: pending.bearer, accountID: record.accountID)
        try Task.checkCancellation()
        try checkAccess(pending)
        if vault.active == nil {
            try vault.save(record)
            try Task.checkCancellation()
            try vault.activate(record.ref, deadline: pending.deadline)
        }
        guard vault.active?.ref == record.ref else { throw FinanceFailure.expired }
        try checkAccess(pending)
        session = record
        candidate = nil
        notBefore = .distantPast
        return Result(state: .signedIn(email), deadline: pending.deadline)
    }

    private func rotate(_ active: FinanceStorage.Active) async throws -> Candidate {
        var record = try vault.read(active.ref)
        guard record.phase != .p2Pending, record.attempts < 2,
              record.phase == .ready || record.retryAt != nil else { throw FinanceFailure.expired }
        let start = clock.now()
        if let retry = record.retryAt, start < retry { throw FinanceFailure.rateLimited }
        guard start < active.deadline else { throw FinanceFailure.expired }
        let original = record
        record.phase = .p1Only
        record.attempts += 1
        record.retryAt = nil
        let attempt = record
        do {
            let grant = try await api.refresh(record.token, ref: record.ref) {
                try await self.markFirstProof(attempt, active: active)
            } beforeP2: {
                try await self.markPending(attempt, active: active)
            }
            try Task.checkCancellation()
            guard vault.active == active, try vault.read(record.ref).phase == .p2Pending else {
                throw FinanceFailure.invalid
            }
            let pending = try prepare(grant, ref: record.ref, start: start, previous: record)
            try vault.save(pending.record)
            try vault.tightenDeadline(active, to: pending.deadline)
            return pending
        } catch {
            // If the second proof could have reached Finance, R1 is never
            // offered again, even when saving R2 failed or the app crashed.
            let current = try vault.read(record.ref)
            if current.attempts == original.attempts && current.phase == original.phase { throw error }
            guard current.phase == .p1Only else { throw FinanceFailure.expired }
            let failure = error as? FinanceFailure
            if error is FinanceNotConnected {
                try vault.save(original)
                throw error
            }
            guard record.attempts == 1, error is FinanceBackoff || failure == .timeout else {
                throw FinanceFailure.expired
            }
            record.retryAt = clock.now().addingTimeInterval((error as? FinanceBackoff)?.seconds ?? 1)
            try vault.save(record)
            throw error
        }
    }

    private func markFirstProof(_ attempt: FinanceCredential, active: FinanceStorage.Active) throws {
        try Task.checkCancellation()
        guard vault.active == active, clock.now() < active.deadline else { throw FinanceFailure.expired }
        try vault.save(attempt)
        try Task.checkCancellation()
        guard clock.now() < active.deadline else { throw FinanceFailure.expired }
    }

    private func markPending(_ attempt: FinanceCredential, active: FinanceStorage.Active) throws {
        try Task.checkCancellation()
        var current = try vault.read(attempt.ref)
        guard clock.now() < active.deadline, vault.active == active, current.generation == attempt.generation,
              current.attempts == attempt.attempts, current.phase == .p1Only else { throw FinanceFailure.expired }
        current.phase = .p2Pending
        try vault.save(current)
        try Task.checkCancellation()
        guard clock.now() < active.deadline else { throw FinanceFailure.expired }
    }

    func end(remote: Bool) async -> Result {
        candidate = nil
        let record = session
        if let active = vault.active {
            do { try vault.retire(active.ref) }
            catch { return Result(state: .failed(.localLogout, .logout)) }
        }
        session = nil
        var result = Result(state: .signedOut)
        if remote, let record {
            do { try await api.logout(record.token, ref: record.ref) }
            catch { result = Result(state: .failed(.remoteLogout, .login)) }
        }
        vault.collect()
        return result
    }
}
