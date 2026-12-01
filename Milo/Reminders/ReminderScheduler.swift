import Foundation
import UserNotifications

/// The parts of UNUserNotificationCenter Milo uses, so tests can use a fake.
protocol NotificationScheduling: Sendable {
    func requestAuthorization() async -> Bool
    func add(id: String, title: String, body: String, components: DateComponents, repeats: Bool) async throws
    func pendingIDs() async -> [String]
    func removePending(ids: [String]) async
}

struct SystemNotificationScheduler: NotificationScheduling {
    func requestAuthorization() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: return true
        case .denied: return false
        default: return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        }
    }
    func add(id: String, title: String, body: String, components: DateComponents, repeats: Bool) async throws {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        // No time zone in the components: the notification follows the phone's local wall-clock time,
        // so "9am" stays 9am after travelling or a clock change.
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: repeats)
        try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }
    func pendingIDs() async -> [String] {
        await UNUserNotificationCenter.current().pendingNotificationRequests().map(\.identifier)
    }
    func removePending(ids: [String]) async {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
    }
}

/// Lets reminders and nudges show while Milo is open. Without a delegate, iOS silently drops
/// a notification that fires while the app is on screen.
final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate, Sendable {
    static let shared = NotificationPresenter()

    func install() { UNUserNotificationCenter.current().delegate = self }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }
}

/// Turns reminders into local notifications. Everything Milo schedules has an ID starting `milo.`.
struct ReminderScheduler {
    static let prefix = "milo.reminder."
    /// iOS keeps at most 64 pending notifications per app; leave room for Milo's own nudges.
    static let limit = 56

    let center: any NotificationScheduling
    var calendar: Calendar = .current

    struct Request: Equatable {
        var id: String
        var components: DateComponents
        var repeats: Bool
        var nextFire: Date
    }

    static func components(for anchor: Date, recurrence: Recurrence, calendar: Calendar) -> DateComponents {
        switch recurrence {
        case .none: return calendar.dateComponents([.year, .month, .day, .hour, .minute], from: anchor)
        case .daily: return calendar.dateComponents([.hour, .minute], from: anchor)
        case .weekly: return calendar.dateComponents([.weekday, .hour, .minute], from: anchor)
        case .monthly: return calendar.dateComponents([.day, .hour, .minute], from: anchor)
        case .weekdays: return calendar.dateComponents([.hour, .minute], from: anchor)
        }
    }

    /// The notification requests for one reminder (five for weekdays, one otherwise). Empty if it won't fire again.
    func requests(for r: Reminder, now: Date) -> [Request] {
        guard !r.completed, let next = r.nextFire(after: now, calendar: calendar) else { return [] }
        let base = Self.prefix + r.id.uuidString
        if r.recurrence == .weekdays {
            let hm = Self.components(for: r.anchor, recurrence: .daily, calendar: calendar)
            return (2...6).map { wd in
                var c = hm; c.weekday = wd
                let fire = calendar.nextDate(after: now, matching: c, matchingPolicy: .nextTime) ?? next
                return Request(id: "\(base).\(wd)", components: c, repeats: true, nextFire: fire)
            }
        }
        return [Request(id: base, components: Self.components(for: r.anchor, recurrence: r.recurrence, calendar: calendar),
                        repeats: r.recurrence != .none, nextFire: next)]
    }

    /// Clears Milo's reminder notifications and schedules the soonest ones again. Run at launch and after any change,
    /// which also repairs drift (an edited clock, a restore, a reinstall).
    @discardableResult
    func reschedule(_ reminders: [Reminder], now: Date = .now) async -> Int {
        let existing = await center.pendingIDs().filter { $0.hasPrefix(Self.prefix) }
        await center.removePending(ids: existing)
        let all = reminders.flatMap { r in requests(for: r, now: now).map { (r, $0) } }
            .sorted { $0.1.nextFire < $1.1.nextFire }
            .prefix(Self.limit)
        var added = 0
        for (r, req) in all {
            do {
                try await center.add(id: req.id, title: r.title, body: r.notes.isEmpty ? "Milo's reminding you." : r.notes,
                                     components: req.components, repeats: req.repeats)
                added += 1
            } catch { continue }
        }
        return added
    }
}
