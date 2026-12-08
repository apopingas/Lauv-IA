import Foundation
import UserNotifications
import UIKit

/// Envía notificaciones locales cuando la IA termina de responder o crear una imagen
/// mientras la app está en segundo plano.
@MainActor
final class NotificationManager {
    static let shared = NotificationManager()
    private var requested = false

    private init() {}

    func requestAuthorizationIfNeeded() {
        guard !requested else { return }
        requested = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func notifyFinished(title: String, body: String) {
        guard UIApplication.shared.applicationState != .active else { return }

        let cleanBody = body
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "*", with: "")
            .replacingOccurrences(of: "#", with: "")
            .trimmed
        guard !cleanBody.isEmpty else { return }

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = cleanBody.count > 140 ? String(cleanBody.prefix(140)) + "…" : cleanBody
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: "lauv.reply.\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }
}
