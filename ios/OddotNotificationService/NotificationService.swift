import Foundation
import OddotMobileCore
import UserNotifications

final class NotificationService: UNNotificationServiceExtension {
    private let lock = NSLock()
    private var delivery: ((UNNotificationContent) -> Void)?
    private var generic: UNNotificationContent = UNNotificationContent()
    private let group = "group.local.oddot.mobile"

    override func didReceive(
        _ request: UNNotificationRequest,
        withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        let fallback = UNMutableNotificationContent()
        fallback.title = Locale.preferredLanguages.first?.hasPrefix("zh") == true ? "奇异点" : "Oddot"
        fallback.body =
            Locale.preferredLanguages.first?.hasPrefix("zh") == true
            ? "有新的进展，点击查看" : "New activity. Tap to view."
        fallback.sound = request.content.sound
        fallback.categoryIdentifier = "ODDOT_UPDATE"
        let info = request.content.userInfo
        // Only retain the authenticated envelope inputs. Never trust an outer route or alert.
        for key in ["enc", "device_id", "oddot_v"] { fallback.userInfo[key] = info[key] }
        lock.lock()
        generic = fallback
        delivery = contentHandler
        lock.unlock()
        guard let defaults = UserDefaults(suiteName: group),
            defaults.object(forKey: "hideLockscreenPreview") as? Bool == false,
            let device = info["device_id"] as? String, let enc = info["enc"] as? String,
            defaults.bool(forKey: "unlockedOnly." + device),
            let key = try? MobileKeychain(pushAccessGroup: group).pushKey(deviceID: device),
            let payload = try? EncryptedPushCodec.decrypt(enc: enc, pushKey: key, deviceID: device),
            let best = fallback.mutableCopy() as? UNMutableNotificationContent
        else {
            finish(nil)
            return
        }
        best.title = payload.title
        best.body = payload.body
        best.badge = NSNumber(value: max(0, payload.badge))
        best.userInfo["route"] = payload.route
        if payload.silent { best.sound = nil }
        finish(best)
    }

    private func finish(_ content: UNNotificationContent?) {
        lock.lock()
        let callback = delivery
        delivery = nil
        let result = content ?? generic
        lock.unlock()
        callback?(result)
    }

    override func serviceExtensionTimeWillExpire() { finish(nil) }
}
