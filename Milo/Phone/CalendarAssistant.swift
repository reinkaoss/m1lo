import EventKit
import Foundation
import Observation

struct CalendarEventInfo: Equatable, Sendable {
    var title: String
    var start: Date
    var end: Date
    var isAllDay: Bool
}

struct EventDraft: Codable, Equatable, Sendable {
    var title: String
    var start: Date
    var minutes: Int = 60
    var notes: String = ""
}

/// The calendar, behind a protocol so tests use a fake. Milo only writes after the user taps a card.
@MainActor protocol CalendarStoring: AnyObject {
    func requestAccess() async -> Bool
    var hasAccess: Bool { get }
    func events(from: Date, to: Date) -> [CalendarEventInfo]
    /// Adds the event; returns the name of the calendar it went into.
    func add(_ draft: EventDraft) throws -> String
}

@MainActor final class SystemCalendar: CalendarStoring {
    private let store = EKEventStore()

    var hasAccess: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }

    func requestAccess() async -> Bool {
        if hasAccess { return true }
        return (try? await store.requestFullAccessToEvents()) ?? false
    }

    func events(from: Date, to: Date) -> [CalendarEventInfo] {
        guard hasAccess else { return [] }
        let predicate = store.predicateForEvents(withStart: from, end: to, calendars: nil)
        return store.events(matching: predicate).sorted { $0.startDate < $1.startDate }
            .map { CalendarEventInfo(title: $0.title ?? "Event", start: $0.startDate, end: $0.endDate, isAllDay: $0.isAllDay) }
    }

    func add(_ d: EventDraft) throws -> String {
        let e = EKEvent(eventStore: store)
        e.title = d.title
        e.startDate = d.start
        e.endDate = d.start.addingTimeInterval(Double(d.minutes) * 60)
        e.notes = d.notes.isEmpty ? nil : d.notes
        e.calendar = store.defaultCalendarForNewEvents
        try store.save(e, span: .thisEvent)
        return e.calendar?.title ?? "your calendar"
    }
}

/// Understands calendar requests in chat: adding events (always via a card) and "what's on…" questions.
@MainActor @Observable
final class CalendarAssistant {
    private let calendar: any CalendarStoring
    private let cal: Calendar
    private let now: () -> Date

    init(calendar: any CalendarStoring, cal: Calendar = .current, now: @escaping () -> Date = { .now }) {
        self.calendar = calendar
        self.cal = cal
        self.now = now
    }

    var hasAccess: Bool { calendar.hasAccess }

    enum Request: Equatable {
        case add(EventDraft)
        case addNeedsTime(title: String, hint: String)
        case read(from: Date, to: Date, label: String)
    }

    // MARK: Understanding

    static func isAddRequest(_ lower: String) -> Bool {
        lower.range(of: #"\b(add|put|schedule|book|pencil)\b.*\b(calendar|diary|meeting|appointment|event)\b|\bto my (calendar|diary)\b|^schedule\b|^book (a|an|me)\b"#,
                    options: .regularExpression) != nil
    }

    static func isReadRequest(_ lower: String) -> Bool {
        if lower.range(of: #"\b(check|look at|see|read|show|open|go through)\b.*\b(calendar|diary|schedule|agenda)\b|\bmy (\w+ )?(calendar|diary|agenda)\b\??\s*$"#,
                       options: .regularExpression) != nil { return true }
        return lower.range(of: #"\b(what'?s|what is|what do i have|anything|am i (free|busy)|my (schedule|calendar|plans))\b.*\b(today|tonight|tomorrow|this week|next week|on (monday|tuesday|wednesday|thursday|friday|saturday|sunday)|calendar|diary|schedule|plans)\b"#,
                    options: .regularExpression) != nil
    }

    func parse(_ text: String) -> Request? {
        let lower = text.lowercased()
        if Self.isReadRequest(lower) && !Self.isAddRequest(lower) { return readRange(lower) }
        guard Self.isAddRequest(lower) else { return nil }

        var date: Date?
        var ranges: [Range<String.Index>] = []
        var minutes = 60
        for m in DateText.detect(in: text, now: now(), calendar: cal) {
            if date == nil { date = m.date; if m.duration > 0 { minutes = Int(m.duration / 60) } }
            ranges.append(m.range)
        }
        if let r = lower.range(of: #"\bfor (\d+) ?(min|mins|minutes|hour|hours|hr|hrs)\b"#, options: .regularExpression) {
            let s = String(lower[r]); let n = Int(s.filter(\.isNumber)) ?? 1
            minutes = s.contains("h") ? n * 60 : n
        }
        var title = ReminderParser.title(from: text, removing: ranges)
        for p in [#"(?i)\b(add|put|schedule|book|pencil in)\b( (an?|the|me))?( (event|meeting|appointment))?( (for|called))?"#,
                  #"(?i)\b(to|in|into|on) my (calendar|diary)\b"#, #"(?i)\bfor \d+ ?(min|mins|minutes|hour|hours|hr|hrs)\b"#] {
            title = title.replacingOccurrences(of: p, with: " ", options: .regularExpression)
        }
        title = title.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?;:-"))
        title = title.capitalisedFirst
        if title.isEmpty { title = "Event" }

        let hasTime = lower.range(of: #"(\d\s?(am|pm)\b|\b\d{1,2}[:.]\d{2}\b|\bnoon\b|\bmidday\b|\bat \d{1,2}\b)"#, options: .regularExpression) != nil
        let vague = lower.range(of: #"\b(sometime|some time|at some point|next week|this week|soon|later)\b"#, options: .regularExpression)
        guard let d = date, hasTime, vague == nil || hasTime && date != nil && lower.contains(" at ") else {
            let hint = vague.map { String(lower[$0]) } ?? (date != nil ? "that day" : "")
            return .addNeedsTime(title: title, hint: hint)
        }
        return .add(EventDraft(title: title, start: d, minutes: max(5, min(minutes, 24 * 60))))
    }

    private func readRange(_ lower: String) -> Request {
        let today = cal.startOfDay(for: now())
        func day(_ offset: Int) -> Date { cal.date(byAdding: .day, value: offset, to: today)! }
        if lower.contains("tomorrow") { return .read(from: day(1), to: day(2), label: "Tomorrow") }
        if lower.contains("next week") {
            let start = cal.nextDate(after: today, matching: DateComponents(weekday: 2), matchingPolicy: .nextTime) ?? day(7)
            return .read(from: start, to: cal.date(byAdding: .day, value: 7, to: start)!, label: "Next week")
        }
        if lower.contains("this week") { return .read(from: now(), to: day(7), label: "This week") }
        let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        if let i = weekdays.firstIndex(where: { lower.contains($0) }) {
            let start = cal.nextDate(after: today.addingTimeInterval(-1), matching: DateComponents(weekday: i + 1), matchingPolicy: .nextTime) ?? today
            return .read(from: start, to: cal.date(byAdding: .day, value: 1, to: start)!, label: "On \(weekdays[i].capitalized)")
        }
        return .read(from: now(), to: day(1), label: "Today")
    }

    // MARK: Chat

    func intercept(_ text: String) async -> Interception? {
        guard let request = parse(text) else { return nil }
        switch request {
        case .addNeedsTime(let title, let hint):
            let when = hint.isEmpty ? "" : " You said \u{201C}\(hint)\u{201D}."
            return Interception(reply: "Which day and time should I put \u{201C}\(title)\u{201D} in your calendar?\(when) For example: \u{201C}add \(title.lowercasedFirst) on Friday at 1pm\u{201D}.")
        case .add(let draft):
            let card = ActionCard(kind: .calendarEvent, title: draft.title,
                                  detail: "\(format(draft.start, "EEE d MMM, HH:mm")) for \(Self.duration(draft.minutes))",
                                  payload: ActionCard.payload(draft), primaryLabel: "Add to calendar",
                                  note: nil)
            return Interception(reply: "Shall I add this to your calendar?", context: MessageContext(card: card))
        case .read(let from, let to, let label):
            guard await calendar.requestAccess() else {
                return Interception(reply: "I can't see your calendar. To let me, allow Milo full calendar access in the iPhone's Settings \u{2192} Milo \u{2192} Calendars.")
            }
            let events = calendar.events(from: from, to: to)
            guard !events.isEmpty else { return Interception(reply: "\(label) your calendar is clear.") }
            let multiDay = cal.dateComponents([.day], from: from, to: to).day ?? 1 > 1
            let lines = events.prefix(12).map { e -> String in
                let day = multiDay ? format(e.start, "EEE") + " " : ""
                let time = e.isAllDay ? "all day" : format(e.start, "HH:mm")
                return "\u{2022} \(day)\(time): \(e.title)"
            }
            let more = events.count > 12 ? "\n…and \(events.count - 12) more." : ""
            return Interception(reply: "\(label) you have:\n" + lines.joined(separator: "\n") + more)
        }
    }

    func accept(_ card: ActionCard) async -> (ActionCard.Status, String?) {
        guard let draft = card.decodePayload(EventDraft.self) else { return (.failed, "That event couldn't be read.") }
        guard await calendar.requestAccess() else {
            return (.failed, "Calendar access is off. Allow it in the iPhone's Settings \u{2192} Milo \u{2192} Calendars, then try again.")
        }
        do {
            let name = try calendar.add(draft)
            return (.done, "Added to your \u{201C}\(name)\u{201D} calendar.")
        } catch { return (.failed, error.localizedDescription) }
    }

    /// British formatting in the calendar's own time zone.
    private func format(_ d: Date, _ pattern: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB"); f.calendar = cal; f.timeZone = cal.timeZone; f.dateFormat = pattern
        return f.string(from: d)
    }

    static func duration(_ m: Int) -> String {
        m % 60 == 0 ? "\(m / 60) hour\(m == 60 ? "" : "s")" : (m > 60 ? "\(m / 60) h \(m % 60) min" : "\(m) min")
    }
}
