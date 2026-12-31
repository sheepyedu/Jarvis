import Combine
import SwiftUI

/// Only the display state and user actions cross into the desktop.
@MainActor protocol FinanceLoginModel: ObservableObject {
    var state: FinanceLoginState { get }
    var states: Published<FinanceLoginState>.Publisher { get }
    var signInAvailable: Bool { get }
    func enterGuest()
    func restore()
    func login()
    func cancel()
    func retry()
    func logout()
    func checkDeadline()
}

extension FinanceSession: FinanceLoginModel {
    var states: Published<FinanceLoginState>.Publisher { $state }
}

extension FinanceLoginState {
    var hasDesktopAccess: Bool {
        switch self {
        case .signedIn, .guest: return true
        default: return false
        }
    }

    var canCancelLogin: Bool {
        switch self {
        case .waiting, .verifying, .failed(_, .verify): return true
        default: return false
        }
    }
}

extension FinanceLoginModel {
    var desktopAccount: FinanceAccount? {
        switch state {
        case .signedIn(let email): return FinanceAccount(email: email, logout: logout, signIn: nil)
        case .guest: return FinanceAccount(email: nil, logout: logout, signIn: signInAvailable ? login : nil)
        default: return nil
        }
    }

    func openDesktop(reveal: () -> Void, action: () -> Void) {
        checkDeadline()
        reveal()
        if state.hasDesktopAccess { action() }
    }

    func performLoginAction(for displayed: FinanceLoginState) {
        guard state == displayed else { return }
        switch displayed {
        case .signedOut: login()
        case .failed: retry()
        default: break
        }
    }
}

struct FinanceAccount {
    let email: String?
    let logout: @MainActor () -> Void
    let signIn: (@MainActor () -> Void)?

    static func logoutNotice(_ english: Bool) -> String {
        english
            ? "Guests and other accounts can access the data on this Mac. Paired devices will keep syncing."
            : "游客和其他账号也能使用此 Mac 上的数据。已配对的设备将继续同步。"
    }
}

extension EnvironmentValues {
    // Standalone preference previews need neither a session nor access to the Keychain.
    @Entry var financeAccount: FinanceAccount? = nil
}

extension FinanceFailure {
    func message(english: Bool) -> String {
        func t(_ zh: String, _ en: String) -> String { english ? en : zh }
        switch self {
        case .configuration:
            return t("此版本暂不支持 MemoraX 登录。", "MemoraX sign-in is unavailable in this build.")
        case .unavailable:
            return t("此 Mac 暂时无法登录。请检查默认浏览器、本机回调、安全密钥支持和应用签名。", "Sign-in unavailable. Check the default browser, local callback, secure key support and app signing.")
        case .locked:
            return t("钥匙串已锁定。请解锁后重试。", "Unlock your keychain and try again.")
        case .storage:
            return t("无法安全读写登录信息。请检查钥匙串和磁盘权限后重试。", "Couldn’t access secure sign-in data. Check keychain and disk permissions.")
        case .expired:
            return t("登录已过期，请重新登录。", "Your session has expired. Sign in again.")
        case .invalid:
            return t("无法确认登录信息，请重新登录。", "Couldn’t verify your sign-in details. Sign in again.")
        case .network:
            return t("暂时无法核对账号，请检查网络后重试。", "Couldn’t verify your account. Check your connection and try again.")
        case .denied:
            return t("授权未通过，请重新登录。", "Authorization was denied. Sign in again.")
        case .timeout:
            return t("登录超时，请重新登录。", "Sign-in timed out. Try again.")
        case .rateLimited:
            return t("请求过于频繁，请稍后重试。", "Too many requests. Try again later.")
        case .remoteLogout:
            return t("此 Mac 已退出登录，尚未确认远程撤销。可在 MemoraX 官网撤销授权。", "Signed out on this Mac. Remote revocation is unconfirmed. You can revoke access on the MemoraX website.")
        case .localLogout:
            return t("本机退出未完成，重启后可能恢复登录。请重试退出，或前往 MemoraX 官网撤销授权。", "Sign-out is incomplete. This session could return after a restart. Retry sign-out or revoke access on the MemoraX website.")
        }
    }
}
