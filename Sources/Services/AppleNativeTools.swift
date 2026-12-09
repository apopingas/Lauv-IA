import Foundation
import UIKit
import EventKit
import UserNotifications

/// Herramientas nativas de iPhone (Portapapeles, Calendario, Recordatorios y Notificaciones locales).
enum AppleNativeTools {
    private static let eventStore = EKEventStore()

    // MARK: - Portapapeles

    @MainActor
    static func readClipboard() -> [String: Any] {
        let text = UIPasteboard.general.string ?? ""
        return ["ok": true, "text": String(text.prefix(20_000)), "is_empty": text.isEmpty]
    }

    @MainActor
    static func writeClipboard(_ text: String) -> [String: Any] {
        UIPasteboard.general.string = text
        return ["ok": true, "copied_chars": text.count]
    }

    // MARK: - Calendario

    static func listCalendarEvents(daysAhead: Int = 7) async throws -> [[String: Any]] {
        let granted = try await requestCalendarAccess()
        guard granted else {
            throw NativeToolError.message("Permiso de Calendario denegado. Actívalo en Ajustes del iPhone.")
        }

        let start = Date()
        let end = Calendar.current.date(byAdding: .day, value: max(1, min(daysAhead, 60)), to: start) ?? start.addingTimeInterval(86400 * 7)
        let predicate = eventStore.predicateForEvents(withStart: start, end: end, calendars: nil)
        let events = eventStore.events(matching: predicate)
        let fmt = ISO8601DateFormatter()

        return events.prefix(40).map { ev in
            [
                "title": ev.title ?? "Sin título",
                "start": fmt.string(from: ev.startDate),
                "end": fmt.string(from: ev.endDate),
                "location": ev.location ?? "",
                "notes": ev.notes ?? ""
            ]
        }
    }

    static func createCalendarEvent(title: String, startISO: String, durationMinutes: Int = 60, notes: String = "") async throws -> [String: Any] {
        let granted = try await requestCalendarAccess()
        guard granted else {
            throw NativeToolError.message("Permiso de Calendario denegado.")
        }

        let start = parseDate(startISO) ?? Date().addingTimeInterval(3600)
        let end = start.addingTimeInterval(TimeInterval(max(5, durationMinutes) * 60))

        let event = EKEvent(eventStore: eventStore)
        event.title = title
        event.startDate = start
        event.endDate = end
        event.notes = notes.isEmpty ? nil : notes
        event.calendar = eventStore.defaultCalendarForNewEvents

        try eventStore.save(event, span: .thisEvent)
        return [
            "ok": true,
            "title": title,
            "start": ISO8601DateFormatter().string(from: start),
            "end": ISO8601DateFormatter().string(from: end)
        ]
    }

    // MARK: - Recordatorios

    static func listReminders(includeCompleted: Bool = false) async throws -> [[String: Any]] {
        let granted = try await requestRemindersAccess()
        guard granted else {
            throw NativeToolError.message("Permiso de Recordatorios denegado.")
        }

        let predicate = includeCompleted
            ? eventStore.predicateForReminders(in: nil)
            : eventStore.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)

        let items: [EKReminder] = await withCheckedContinuation { continuation in
            eventStore.fetchReminders(matching: predicate) { result in
                continuation.resume(returning: result ?? [])
            }
        }

        let fmt = ISO8601DateFormatter()
        return items.prefix(40).map { rem in
            var dict: [String: Any] = [
                "title": rem.title ?? "Sin título",
                "completed": rem.isCompleted
            ]
            if let due = rem.dueDateComponents?.date {
                dict["due"] = fmt.string(from: due)
            }
            return dict
        }
    }

    static func createReminder(title: String, dueISO: String? = nil, notes: String = "") async throws -> [String: Any] {
        let granted = try await requestRemindersAccess()
        guard granted else {
            throw NativeToolError.message("Permiso de Recordatorios denegado.")
        }

        let reminder = EKReminder(eventStore: eventStore)
        reminder.title = title
        reminder.notes = notes.isEmpty ? nil : notes
        reminder.calendar = eventStore.defaultCalendarForNewReminders()
        if let dueISO, let date = parseDate(dueISO) {
            reminder.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        }

        try eventStore.save(reminder, commit: true)
        return ["ok": true, "title": title]
    }

    // MARK: - Notificaciones locales

    static func scheduleNotification(title: String, body: String, delaySeconds: Int = 5) async throws -> [String: Any] {
        let center = UNUserNotificationCenter.current()
        let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
        guard granted else {
            throw NativeToolError.message("Permiso de Notificaciones denegado.")
        }

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: TimeInterval(max(1, delaySeconds)), repeats: false)
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: trigger)
        try await center.add(req)
        return ["ok": true, "title": title, "in_seconds": max(1, delaySeconds)]
    }

    // MARK: - Permisos y fechas

    private static func requestCalendarAccess() async throws -> Bool {
        if #available(iOS 17.0, *) {
            return try await eventStore.requestFullAccessToEvents()
        } else {
            return try await withCheckedContinuation { cont in
                eventStore.requestAccess(to: .event) { ok, _ in cont.resume(returning: ok) }
            }
        }
    }

    private static func requestRemindersAccess() async throws -> Bool {
        if #available(iOS 17.0, *) {
            return try await eventStore.requestFullAccessToReminders()
        } else {
            return try await withCheckedContinuation { cont in
                eventStore.requestAccess(to: .reminder) { ok, _ in cont.resume(returning: ok) }
            }
        }
    }

    private static func parseDate(_ iso: String) -> Date? {
        let clean = iso.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        let isoFmt = ISO8601DateFormatter()
        isoFmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = isoFmt.date(from: clean) { return d }
        isoFmt.formatOptions = [.withInternetDateTime]
        if let d = isoFmt.date(from: clean) { return d }
        let basic = DateFormatter()
        basic.dateFormat = "yyyy-MM-dd HH:mm"
        return basic.date(from: clean)
    }

    private enum NativeToolError: LocalizedError {
        case message(String)
        var errorDescription: String? {
            switch self {
            case .message(let text): return text
            }
        }
    }
}
