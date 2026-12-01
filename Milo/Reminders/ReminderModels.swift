import Foundation

enum Recurrence: String, Codable, CaseIterable, Sendable {
    case none, daily, weekdays, weekly, monthly
    var label: String {
        switch self {
        case .none: "Once"
        case .daily: "Every day"
        case .weekdays: "Every weekday"
        case .weekly: "Every week"
        case .monthly: "Every month"
        }
    }
}

/// A reminder before it's scheduled: what the parser, the model or the editor proposes.
struct ReminderDraft: Codable, Hashable, Sendable {
    var title: String
    /// First (or only) time it fires, as a wall-clock time in the user's calendar.
    var date: Date
    var recurrence: Recurrence = .none
    var notes: String = ""
}

struct Reminder: Identifiable, Hashable, Sendable {
    let id: UUID
    var title: String
    var notes: String
    /// The first time, which defines the wall-clock time and weekday/day for repeats.
    var anchor: Date
    var recurrence: Recurrence
    var completed: Bool
    let createdAt: Date

    /// When it fires next after `now` (nil once a one-off has passed).
    func nextFire(after now: Date, calendar: Calendar = .current) -> Date? {
        switch recurrence {
        case .none: return anchor > now ? anchor : nil
        case .weekdays:
            let hm = calendar.dateComponents([.hour, .minute], from: anchor)
            return (2...6).compactMap { wd -> Date? in
                var c = hm; c.weekday = wd
                return calendar.nextDate(after: max(now, anchor.addingTimeInterval(-1)), matching: c, matchingPolicy: .nextTime)
            }.min()
        default:
            if anchor > now { return anchor }
            return calendar.nextDate(after: now, matching: ReminderScheduler.components(for: anchor, recurrence: recurrence, calendar: calendar),
                                     matchingPolicy: .nextTime)
        }
    }

    func isOverdue(now: Date) -> Bool { !completed && recurrence == .none && anchor <= now }
}

enum ReminderFormat {
    static func describe(_ date: Date, recurrence: Recurrence, calendar: Calendar = .current, now: Date = .now) -> String {
        let time = date.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(Locale(identifier: "en_GB")))
        switch recurrence {
        case .none:
            let day: String
            if calendar.isDate(date, inSameDayAs: now) { day = "today" }
            else if let t = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: t) { day = "tomorrow" }
            else { day = date.formatted(Date.FormatStyle().weekday(.abbreviated).day().month(.abbreviated).locale(Locale(identifier: "en_GB"))) }
            return "\(day) at \(time)"
        case .daily: return "every day at \(time)"
        case .weekdays: return "every weekday at \(time)"
        case .weekly: return "every \(date.formatted(Date.FormatStyle().weekday(.wide).locale(Locale(identifier: "en_GB")))) at \(time)"
        case .monthly: return "on day \(calendar.component(.day, from: date)) of every month at \(time)"
        }
    }
}
