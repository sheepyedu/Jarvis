import CryptoKit
import Foundation
import Security

struct FinanceKeychain: FinanceKeys {
    private var protection: CFString { kSecAttrAccessibleWhenUnlockedThisDeviceOnly }

    private static func failure(_ status: OSStatus) -> FinanceFailure {
        switch status {
        case errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled: return .locked
        case errSecItemNotFound: return .expired
        case errSecNotAvailable, errSecMissingEntitlement, errSecParam: return .unavailable
        default: return .storage
        }
    }

    static func failure(_ error: Unmanaged<CFError>?) -> FinanceFailure {
        guard let error = error?.takeRetainedValue(), let status = OSStatus(exactly: CFErrorGetCode(error))
        else { return .unavailable }
        return failure(status)
    }

    private func check(_ status: OSStatus) throws {
        if status != errSecSuccess { throw Self.failure(status) }
    }

    // Never use the first group implicitly. It may be shared by unrelated apps.
    private func accessGroup() throws -> String {
        let bundleID = "local.jarvis.desktop"
        guard Bundle.main.bundleIdentifier == bundleID, let task = SecTaskCreateFromSelf(nil),
              let team = SecTaskCopyValueForEntitlement(task, "com.apple.developer.team-identifier" as CFString, nil) as? String,
              let group = SecTaskCopyValueForEntitlement(task, "com.apple.application-identifier" as CFString, nil) as? String,
              team.wholeMatch(of: #/[A-Z0-9]{10}/#) != nil, group == team + "." + bundleID,
              let groups = SecTaskCopyValueForEntitlement(task, "keychain-access-groups" as CFString, nil) as? [String],
              groups == [group] else { throw FinanceFailure.unavailable }
        return group
    }

    private func query(_ ref: String, key: Bool) throws -> [String: Any] {
        guard let config = FinanceConfig.current else { throw FinanceFailure.configuration }
        guard !ref.isEmpty else { throw FinanceFailure.invalid }
        let service = "local.jarvis.desktop.finance.\(FinanceConfig.origin).\(config.clientID)"
        var item: [String: Any] = [
            kSecUseDataProtectionKeychain as String: true, kSecAttrAccessGroup as String: try accessGroup(),
            kSecAttrSynchronizable as String: false,
        ]
        if key {
            item[kSecClass as String] = kSecClassKey
            item[kSecAttrKeyClass as String] = kSecAttrKeyClassPrivate
            item[kSecAttrKeyType as String] = kSecAttrKeyTypeECSECPrimeRandom
            item[kSecAttrTokenID as String] = kSecAttrTokenIDSecureEnclave
            item[kSecAttrApplicationTag as String] = Data("\(service).\(ref)".utf8)
        } else {
            item[kSecClass as String] = kSecClassGenericPassword
            item[kSecAttrService as String] = service
            item[kSecAttrAccount as String] = ref
        }
        return item
    }

    func create(ref: String) throws -> String {
        let item = try query(ref, key: true)
        guard SecureEnclave.isAvailable,
              let access = SecAccessControlCreateWithFlags(nil, protection, .privateKeyUsage, nil)
        else { throw FinanceFailure.unavailable }
        let existing = SecItemCopyMatching(item as CFDictionary, nil)
        guard existing == errSecItemNotFound else {
            throw existing == errSecSuccess ? FinanceFailure.storage : Self.failure(existing)
        }
        let privateAttrs: [String: Any] = [
            kSecAttrIsPermanent as String: true, kSecAttrSynchronizable as String: false,
            kSecAttrAccessGroup as String: item[kSecAttrAccessGroup as String]!,
            kSecAttrApplicationTag as String: item[kSecAttrApplicationTag as String]!,
            kSecAttrAccessControl as String: access,
        ]
        let attributes: [String: Any] = [
            kSecUseDataProtectionKeychain as String: true, kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrTokenID as String: kSecAttrTokenIDSecureEnclave, kSecAttrKeySizeInBits as String: 256,
            kSecPrivateKeyAttrs as String: privateAttrs,
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            throw Self.failure(error)
        }
        do {
            let jkt = try FinanceProof(key: key).thumbprint()
            guard try FinanceProof(key: loadKey(ref)).thumbprint() == jkt else { throw FinanceFailure.storage }
            return jkt
        } catch {
            try dropKey(ref: ref)
            throw error
        }
    }

    private func loadKey(_ ref: String) throws -> SecKey {
        guard SecureEnclave.isAvailable else { throw FinanceFailure.unavailable }
        var item = try query(ref, key: true)
        item[kSecReturnRef as String] = true
        var result: CFTypeRef?
        try check(SecItemCopyMatching(item as CFDictionary, &result))
        guard let result, CFGetTypeID(result) == SecKeyGetTypeID() else { throw FinanceFailure.storage }
        return result as! SecKey
    }

    func proof(ref: String, url: URL, nonce: String?) throws -> String {
        try FinanceProof.sign(key: loadKey(ref), url: url, nonce: nonce)
    }

    func read(ref: String) throws -> Data? {
        var item = try query(ref, key: false)
        item[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(item as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = result as? Data else { throw FinanceFailure.storage }
        return data
    }

    func put(_ data: Data, ref: String) throws {
        var item = try query(ref, key: false)
        let update = [kSecValueData as String: data]
        let status = SecItemUpdate(item as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            item[kSecAttrAccessible as String] = protection
            item[kSecValueData as String] = data
            try check(SecItemAdd(item as CFDictionary, nil))
        } else {
            try check(status)
        }
    }

    private func delete(_ ref: String, key: Bool) throws {
        let status = SecItemDelete(try query(ref, key: key) as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    func remove(ref: String) throws { try delete(ref, key: false) }
    func dropKey(ref: String) throws { try delete(ref, key: true) }
}

#if DEBUG && JARVIS_FINANCE_WORK_TEST
// Work registration is only for a one-process interoperability check.
// Never export the Secure Enclave handle or write any record to the Keychain.
final class FinanceTrialKeys: FinanceKeys, @unchecked Sendable {
    private let lock = NSLock()
    private var keys = [String: SecureEnclave.P256.Signing.PrivateKey]()
    private var records = [String: Data]()

    func create(ref: String) throws -> String {
        guard SecureEnclave.isAvailable, let key = try? SecureEnclave.P256.Signing.PrivateKey()
        else { throw FinanceFailure.unavailable }
        let jkt = try FinanceProof(publicKey: key.publicKey).thumbprint()
        try lock.withLock {
            guard keys[ref] == nil else { throw FinanceFailure.storage }
            keys[ref] = key
        }
        return jkt
    }

    func proof(ref: String, url: URL, nonce: String?) throws -> String {
        guard let key = lock.withLock({ keys[ref] }) else { throw FinanceFailure.expired }
        return try FinanceProof(publicKey: key.publicKey).sign(url: url, nonce: nonce) { input in
            guard let signature = try? key.signature(for: input) else { throw FinanceFailure.unavailable }
            return signature
        }
    }

    func read(ref: String) -> Data? { lock.withLock { records[ref] } }
    func put(_ data: Data, ref: String) { lock.withLock { records[ref] = data } }
    func remove(ref: String) { lock.withLock { records[ref] = nil } }
    func dropKey(ref: String) { lock.withLock { keys[ref] = nil } }
}
#endif
