import Foundation

/// Local suggestions only. The address is never sent to an autodiscovery service.
/// Public references are kept in Tools/IMAPAccountChecks.swift.
struct IMAPAccountForm {
    enum Provider: Equatable {
        case qq, netease163, netease126, yeah, iCloud, gmail, outlook

        static func identify(_ user: String) -> Self? {
            guard user.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
            let parts = user.split(separator:"@",omittingEmptySubsequences:false)
            guard parts.count == 2, !parts[0].isEmpty else { return nil }
            switch parts[1].lowercased() {
            case "qq.com": return .qq
            case "163.com": return .netease163
            case "126.com": return .netease126
            case "yeah.net": return .yeah
            case "icloud.com", "me.com", "mac.com": return .iCloud
            case "gmail.com", "googlemail.com": return .gmail
            case "outlook.com", "hotmail.com", "live.com", "msn.com": return .outlook
            default: return nil
            }
        }
        var suggestedHost: String? {
            switch self {
            case .qq: "imap.qq.com"
            case .netease163: "imap.163.com"
            case .netease126: "imap.126.com"
            case .yeah: "imap.yeah.net"
            case .iCloud: "imap.mail.me.com"
            case .gmail, .outlook: nil
            }
        }
        var settings: URL {
            let url: String = switch self {
            case .qq: "https://mail.qq.com/"
            case .netease163, .netease126, .yeah: "https://email.163.com/"
            case .iCloud: "https://account.apple.com/"
            case .gmail: "https://support.google.com/mail/answer/7126229"
            case .outlook: "https://support.microsoft.com/zh-cn/outlook/pop-imap-and-smtp-settings-for-outlook-com"
            }
            return URL(string:url)!
        }
        var requiresBrowser: Bool { self == .gmail || self == .outlook }
    }

    struct Review: Equatable {
        fileprivate let version: UUID
        let address: String
        let login: String
        let host: String
        let custom: Bool
    }

    private(set) var user = ""
    private(set) var host = ""
    private(set) var password = ""
    private(set) var fullAddress = false
    private var version = UUID()

    var provider: Provider? { Provider.identify(user) }
    var suggestedHost: String? { provider?.suggestedHost }
    var custom: Bool { !host.isEmpty && host.lowercased() != suggestedHost }
    var useAppleName: Bool { provider == .iCloud && !custom && !host.isEmpty }
    var login: String {
        if useAppleName && !fullAddress { return String(user.prefix { $0 != "@" }) }
        return user
    }

    var browserRoute: Provider? {
        if let provider, provider.requiresBrowser { return provider }
        // Managed domains may not identify the provider. Do not ask for a password
        // after the user manually selects a server handled by a dedicated flow.
        switch host.lowercased() {
        case "imap.gmail.com", "imap.googlemail.com": return .gmail
        case "outlook.office365.com", "imap-mail.outlook.com": return .outlook
        default: return nil
        }
    }
    var addressValid: Bool {
        guard !user.isEmpty, user.utf8.count <= 320, user.utf8.allSatisfy({ (32...126).contains($0) }),
            user == user.trimmingCharacters(in:.whitespaces) else { return false }
        if !user.contains("@") { return true } // Provider-specific login name.
        let parts = user.split(separator:"@",omittingEmptySubsequences:false)
        return parts.count == 2 && !parts[0].isEmpty && !parts[0].contains(" ")
            && Self.validHost(String(parts[1]))
    }
    static func validHost(_ host: String) -> Bool {
        host.utf8.contains { (65...90).contains($0) || (97...122).contains($0) }
            && IMAPSetup.accepts(host:host,user:"test",password:"test")
    }
    var canEnterPassword: Bool { addressValid && Self.validHost(host) && browserRoute == nil }
    var review: Review? {
        guard canEnterPassword, IMAPSetup.accepts(host:host,user:login,password:password),
              let encoded = try? JSONEncoder().encode([host,login,password]), encoded.count < 8192 else { return nil }
        return Review(version:version,address:user,login:login,host:host,custom:custom)
    }
    mutating func changeUser(_ value:String) {
        guard value != user else { return }
        clearSecret()
        user = value
        host = suggestedHost ?? ""
        fullAddress = false
    }
    mutating func changeHost(_ value:String) {
        guard value != host else { return }
        clearSecret()
        host = value
        fullAddress = false
    }
    mutating func changeFullAddress(_ value:Bool) {
        guard value != fullAddress else { return }
        clearSecret()
        fullAddress = value
    }
    mutating func changePassword(_ value:String) {
        guard canEnterPassword else { return }
        password = value
        version = UUID()
    }
    mutating func clearSecret() {
        password = ""
        version = UUID()
    }
    mutating func confirmed(_ request: Review) -> ConnectorAction? {
        guard request == review else { return nil }
        defer { clearSecret() }
        return .imap(host:request.host,user:request.login,password:password)
    }
}
