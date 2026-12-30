import Combine
import Foundation

@MainActor final class FinanceSession: ObservableObject {
    @Published private(set) var state: FinanceLoginState = .restoring
    private let engine: FinanceEngine?
    private let clock: FinanceClock
    private var work: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var deadline: Date?
    private var generation = 0
    private var guestReturnState: FinanceLoginState = .signedOut
    var signInAvailable: Bool { engine != nil }

    convenience init() {
        let clock = FinanceClock.live()
        guard let config = FinanceConfig.current else { self.init(engine: nil, clock: clock); return }
        #if DEBUG
        if config.isTrial {
            // Never restore an identity from the Work client or a previous trial.
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            self.init(config: config, clock: clock, keys: FinanceTrialKeys(), root: root)
            return
        }
        #endif
        self.init(config: config, clock: clock, keys: FinanceKeychain(), root: nil)
    }

    private convenience init(config: FinanceConfig, clock: FinanceClock, keys: FinanceKeys, root: URL?) {
        let engine = FinanceEngine(config: config, keys: keys, browser: FinanceBrowserLogin(config: config),
                                   api: FinanceAuthClient(config: config, keys: keys), clock: clock, root: root)
        self.init(engine: engine, clock: clock)
    }

    init(engine: FinanceEngine?, clock: FinanceClock) {
        self.engine = engine
        self.clock = clock
    }

    func restore() {
        guard state == .restoring else { checkDeadline(); return }
        #if JARVIS_SANDBOX
        state = .signedIn("sandbox@example.invalid")
        #else
        start(.restore)
        #endif
    }

    func enterGuest() {
        guard state.canEnterGuest, work == nil else { return }
        // A failed restore can still have a valid saved session. Leave it
        // untouched until the user explicitly retries or restarts the app.
        guestReturnState = state
        resetTimer()
        state = .guest
    }

    func login() {
        guard state == .signedOut || state == .guest else { return }
        if state == .guest, case .failed(_, .restore) = guestReturnState {
            start(.restore)
        } else {
            start(.login)
        }
    }

    func retry() {
        guard case .failed(_, let action) = state else { return }
        start(action)
    }

    func logout() {
        if state == .guest {
            state = guestReturnState
            return
        }
        guard case .signedIn = state else { return }
        start(.logout)
    }

    func cancel() {
        switch state {
        case .waiting, .verifying, .failed(_, .verify): discard(expired: false)
        default: break
        }
    }

    func checkDeadline() {
        if let deadline, clock.now() >= deadline { discard(expired: true) }
    }

    private func start(_ action: FinanceRetry) {
        guard work == nil else { return }
        guard let engine else { state = .failed(.configuration, .login); return }
        resetTimer()
        generation += 1
        let id = generation
        switch action {
        case .restore: state = .restoring
        case .login: state = .waiting
        case .verify: state = .verifying
        case .logout: state = .signingOut
        }
        work = Task { [weak self] in
            let result = await engine.run(action) { [weak self] in
                await self?.showVerification(id)
            }
            self?.complete(id, result)
        }
    }

    private func showVerification(_ id: Int) {
        if id == generation { state = .verifying }
    }

    private func discard(expired: Bool) {
        guard let engine else { return }
        generation += 1
        let id = generation
        resetTimer()
        let previous = work
        previous?.cancel()
        state = .signingOut
        work = Task { [weak self] in
            await previous?.value
            var result = await engine.end(remote: false)
            if expired && result.state == .signedOut { result = .init(state: .failed(.expired, .login)) }
            self?.complete(id, result)
        }
    }

    private func resetTimer() {
        timer?.cancel()
        timer = nil
        deadline = nil
    }

    private func complete(_ id: Int, _ result: FinanceEngine.Result) {
        guard generation == id else { return }
        work = nil
        deadline = result.deadline
        if let limit = result.deadline {
            let remaining = limit.timeIntervalSince(clock.now())
            guard remaining > 0 else { discard(expired: true); return }
            timer = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
                guard self?.generation == id else { return }
                self?.discard(expired: true)
            }
        }
        state = result.state
    }
}
