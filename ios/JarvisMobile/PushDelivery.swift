import CryptoKit
import JarvisMobileCore
import Security
import SwiftUI
import UserNotifications

enum RelaySecret {
    struct Failure: Error { let status: OSStatus }
    private static func query(_ id: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "local.jarvis.mobile.relay",
            kSecAttrAccount as String: id, kSecUseDataProtectionKeychain as String: true,
        ]
    }
    static func get(_ id: String) throws -> String? {
        var search = query(id)
        search[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = result as? Data else { throw Failure(status: status) }
        return String(data: bytes, encoding: .utf8)
    }
    static func set(_ text: String, id: String) throws {
        let search = query(id)
        if text.isEmpty {
            let status = SecItemDelete(search as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw Failure(status: status)
            }
            return
        }
        let attrs: [String: Any] = [
            kSecValueData as String: Data(text.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        var status = SecItemUpdate(search as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(search.merging(attrs) { _, b in b } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }
}

final class PushDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    @MainActor weak var app: MobileAppStore?
    @MainActor var deferredInfo: [AnyHashable: Any]?
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        app?.pushToken = deviceToken
        Task { await app?.checkPush(force: true) }
    }
    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        app?.pushRegistered = false
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions
    {
        [.banner, .sound, .badge]
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await MainActor.run {
            let info = response.notification.request.content.userInfo
            if let app { app.receivePush(info) } else { deferredInfo = info }
        }
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) { completionHandler(nil) }
}

extension MobileAppStore {
    // Core normally allows a shared key after the first unlock. Notification previews have
    // a stricter requirement: while locked, even a previously unlocked device must fail closed.
    func protectPushKey(_ key: SymmetricKey, id: String) throws {
        shared?.set(false, forKey: "unlockedOnly." + id)
        try keys.store(pushKey: key, deviceID: id)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keys.service + ".push", kSecAttrAccount as String: id,
            kSecAttrAccessGroup as String: keys.pushAccessGroup, kSecUseDataProtectionKeychain as String: true,
        ]
        let policy = [kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        guard SecItemUpdate(query as CFDictionary, policy as CFDictionary) == errSecSuccess else {
            throw MobileProtocolError.untrustedPeer
        }
        shared?.set(true, forKey: "unlockedOnly." + id)
    }

    func receivePush(_ info: [AnyHashable: Any]) {
        guard !demo, let id = info["device_id"] as? String, id == mac?.id,
            let blob = info["enc"] as? String, let key = try? keys.pushKey(deviceID: id),
            let payload = try? EncryptedPushCodec.decrypt(enc: blob, pushKey: key, deviceID: id)
        else { return }
        routeNotification(payload.route, deviceID: id)
    }
    func simulatePush() {
        do {
            let id = UUID().uuidString
            let key = SymmetricKey(size: .bits256)
            let original = MobileNotificationPayload(
                kind: .workDone, title: t("Work 任务已完成", "Work complete"),
                body: t("回归测试全部通过。", "All regression tests passed."), route: "work")
            let blob = try EncryptedPushCodec.encrypt(payload: original, pushKey: key, deviceID: id)
            let plain = try EncryptedPushCodec.decrypt(enc: blob, pushKey: key, deviceID: id)
            guard plain == original else { throw MobileProtocolError.invalidFrame }
            pushPreview = plain
        } catch { notify(t("加密验证失败", "Encryption check failed")) }
    }

    func authorizePush() async {
        guard !demo else {
            simulatePush()
            return
        }
        if (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]))
            == true
        {
            UIApplication.shared.registerForRemoteNotifications()
        } else {
            notify(t("请在系统设置中允许通知", "Allow notifications in iOS Settings"))
        }
    }

    func checkPush(force: Bool = false) async {
        guard !demo, !polling, let record = mac, let relay = record.host.relay,
            let link = live, force || Date().timeIntervalSince(lastPushCheck) > 45
        else { return }
        polling = true
        defer { polling = false }
        do {
            guard let identity = try keys.identity(deviceID: record.id) else { return }
            let key = try await link.pushKey()
            let rid = MobileCrypto.deviceRoutingID(macIK: record.host.ik, clientIK: identity.ik)
            let token = try RelaySecret.get(record.tokenAccount)
            let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            func call(_ path: String, body: MobileBody? = nil, query: [URLQueryItem]? = nil) async throws -> MobileBody
            {
                guard var parts = URLComponents(url: relay.appending(path: path), resolvingAgainstBaseURL: false),
                    ["https", "wss"].contains(parts.scheme?.lowercased() ?? "")
                else { throw MobileProtocolError.invalidEndpoint }
                parts.scheme = "https"
                parts.queryItems = query
                guard let url = parts.url else { throw MobileProtocolError.invalidEndpoint }
                var request = URLRequest(url: url, timeoutInterval: 12)
                if let token, !token.isEmpty {
                    request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
                }
                if let body {
                    request.httpMethod = "POST"
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.httpBody = try MobileJSON.encoder().encode(body)
                }
                let (result, status) = try await session.data(for: request)
                guard (status as? HTTPURLResponse)?.statusCode == 200, result.count <= 524288 else {
                    throw MobileProtocolError.invalidFrame
                }
                return try MobileJSON.decoder().decode(MobileBody.self, from: result)
            }
            lastPushCheck = Date()
            if let pushToken, !pushRegistered || force {
                var body: MobileBody = [
                    "rid": .string(rid), "device_id": .string(record.id),
                    "device_token": .string(pushToken.map { String(format: "%02x", $0) }.joined()),
                    "sandbox": .bool(
                        Bundle.main.object(forInfoDictionaryKey: "JarvisPushEnvironment") as? String != "production"),
                ]
                if token == nil {
                    let account = "register-" + record.tokenAccount
                    let proof: String
                    if let saved = try RelaySecret.get(account) {
                        proof = saved
                    } else {
                        proof = SHA256.hash(data: MobileCrypto.randomSecret()).map { String(format: "%02x", $0) }
                            .joined()
                        try RelaySecret.set(proof, id: account)
                    }
                    body["host_secret_hash"] = .string(proof)
                }
                let result = try? await call("v1/push/register", body: body)
                guard live === link else { return }
                pushRegistered = result?["ok"]?.bool == true
            }
            let response = try await call(
                "v1/push/pending", query: [.init(name: "rid", value: rid), .init(name: "device_id", value: record.id)])
            guard live === link else { return }
            for event in response["items"]?.array ?? [] {
                guard event["device_id"]?.string == record.id, let blob = event["enc"]?.string,
                    let payload = try? EncryptedPushCodec.decrypt(enc: blob, pushKey: key, deviceID: record.id)
                else { continue }
                if !payload.silent { pushPreview = payload }
            }
        } catch { if force { notify(t("中继不可用，请检查地址与令牌。", "Check relay URL and token.")) } }
    }
}
