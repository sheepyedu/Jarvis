import CryptoKit
import Foundation
import Security

/// The signing and static agreement keys are app-only. Only the per-device
/// notification key is placed in the shared access group. The app and service
/// extension must both be entitled for the configured group.
public struct MobileKeychain: Sendable {
    public struct Failure: Error, Equatable, Sendable {
        public let status: OSStatus
    }
    public let pushAccessGroup: String
    public let service: String

    public init(pushAccessGroup: String = "group.local.jarvis.mobile", service: String = "local.jarvis.mobile.v1") {
        self.pushAccessGroup = pushAccessGroup
        self.service = service
    }

    public func identity(deviceID: String) throws -> MobileIdentity? {
        guard let bytes = try read(deviceID: deviceID, shared: false) else { return nil }
        guard bytes.count == 64 else { throw MobileProtocolError.invalidLength }
        return try .init(signingKey: bytes.prefix(32), agreementKey: bytes.suffix(32))
    }

    public func store(identity: MobileIdentity, deviceID: String) throws {
        try save(
            identity.signing.rawRepresentation + identity.agreement.rawRepresentation, deviceID: deviceID, shared: false
        )
    }

    public func pushKey(deviceID: String) throws -> SymmetricKey? {
        guard let bytes = try read(deviceID: deviceID, shared: true) else { return nil }
        guard bytes.count == 32 else { throw MobileProtocolError.invalidLength }
        return SymmetricKey(data: bytes)
    }

    public func store(pushKey: SymmetricKey, deviceID: String) throws {
        guard pushKey.bitCount == 256 else { throw MobileProtocolError.invalidLength }
        try save(pushKey.withUnsafeBytes { Data($0) }, deviceID: deviceID, shared: true)
    }

    /// Explicit revocation or unpair only. A temporary link outage leaves keys intact.
    public func remove(deviceID: String) throws {
        // A missing shared entitlement must not prevent deletion of the app-only identity.
        var failure: Failure?
        for shared in [false, true] {
            let status = SecItemDelete(try query(deviceID: deviceID, shared: shared) as CFDictionary)
            if status != errSecSuccess && status != errSecItemNotFound { failure = Failure(status: status) }
        }
        if let failure { throw failure }
    }

    private func query(deviceID: String, shared: Bool) throws -> [String: Any] {
        guard UUID(uuidString: deviceID) != nil, !service.isEmpty, !pushAccessGroup.isEmpty else {
            throw MobileProtocolError.invalidHello
        }
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: deviceID,
            kSecAttrService as String: service + (shared ? ".push" : ".identity"),
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrSynchronizable as String: false,
        ]
        if shared { query[kSecAttrAccessGroup as String] = pushAccessGroup }
        return query
    }

    private func read(deviceID: String, shared: Bool) throws -> Data? {
        var q = try query(deviceID: deviceID, shared: shared)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw Failure(status: status) }
        return data
    }

    private func save(_ bytes: Data, deviceID: String, shared: Bool) throws {
        let q = try query(deviceID: deviceID, shared: shared)
        let values: [String: Any] = [
            kSecValueData as String: bytes,
            kSecAttrAccessible as String: shared
                ? kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly : kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let insert = q.merging(values, uniquingKeysWith: { _, new in new })
        var status = SecItemAdd(insert as CFDictionary, nil)
        if status == errSecDuplicateItem { status = SecItemUpdate(q as CFDictionary, values as CFDictionary) }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }
}
