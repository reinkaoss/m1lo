import EventKit
import Foundation
import Observation

struct CalendarEventInfo: Equatable, Sendable {
    var title: String
    var start: Date
    var end: Date
    var isAllDay: Bool
    /// The calendar it is in: its id and its name as shown ("Work (Gmail)").
    var calendarID = ""
    var calendar = ""
}

struct EventDraft: Codable, Equatable, Sendable {
    var title: String
    var start: Date
    var minutes: Int = 60
    var notes: String = ""
    /// The calendar the user asked for ("my Google calendar"); nil means the iPhone's default.
    var calendarID: String?
    var calendarName: String?
}

/// A calendar Milo can add events to. `account` is where it lives ("iCloud", "Gmail", an email address).
struct CalendarTarget: Equatable, Sendable {
    var id: String
    var title: String
    var account: String
    var isDefault = false

    /// "Work (Gmail)", or just the title when the account adds nothing.
    var display: String {
        account.isEmpty || title.localizedCaseInsensitiveContains(account) ? title : "\(title) (\(account))"
    }
}

/// The calendar, behind a protocol so tests use a fake. Milo only writes after the user taps a card.
@MainActor protocol CalendarStoring: AnyObject {
    func requestAccess() async -> Bool
    var hasAccess: Bool { get }
    func events(from: Date, to: Date) -> [CalendarEventInfo]
    /// Adds the event; returns the name of the calendar it went into.
    func add(_ draft: EventDraft) throws -> String
    /// Every calendar events can be added to, from all accounts on the iPhone.
    func writableCalendars() -> [CalendarTarget]
    /// Every calendar on the iPhone, including ones that can only be read (birthdays, subscriptions).
    func allCalendars() -> [CalendarTarget]
}

extension CalendarStoring {
    func writableCalendars() -> [CalendarTarget] { [] }
    func allCalendars() -> [CalendarTarget] { writableCalendars() }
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
            .map { CalendarEventInfo(title: $0.title ?? "Event", start: $0.startDate, end: $0.endDate, isAllDay: $0.isAllDay,
                                     calendarID: $0.calendar?.calendarIdentifier ?? "", calendar: $0.calendar?.title ?? "") }
    }

    func add(_ d: EventDraft) throws -> String {
        let e = EKEvent(eventStore: store)
        e.title = d.title
        e.startDate = d.start
        e.endDate = d.start.addingTimeInterval(Double(d.minutes) * 60)
        e.notes = d.notes.isEmpty ? nil : d.notes
        e.calendar = d.calendarID.flatMap { store.calendar(withIdentifier: $0) } ?? store.defaultCalendarForNewEvents
        try store.save(e, span: .thisEvent)
        return e.calendar?.title ?? "your calendar"
    }

    func writableCalendars() -> [CalendarTarget] { calendars(writableOnly: true) }
    func allCalendars() -> [CalendarTarget] { calendars(writableOnly: false) }

    private func calendars(writableOnly: Bool) -> [CalendarTarget] {
        guard hasAccess else { return [] }
        let preferred = store.defaultCalendarForNewEvents?.calendarIdentifier
        return store.calendars(for: .event).filter { !writableOnly || $0.allowsContentModifications }.map {
            CalendarTarget(id: $0.calendarIdentifier, title: $0.title, account: $0.source?.title ?? "",
                           isDefault: $0.calendarIdentifier == preferred)
        }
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
        case addNeedsTime(title: String, hint: String, calendar: String? = nil, day: Date? = nil)
        case read(from: Date, to: Date, label: String)
        /// "When's my next meeting?"
        case next
    }

    // MARK: Understanding

    static func isAddRequest(_ lower: String) -> Bool {
        lower.range(of: #"\b(add|put|schedule|book|pencil|write up|set up|create|arrange|organise|organize)\b.*\b(calendar|diary|meeting|appointment|event)\b|\bto my (calendar|diary)\b|^schedule\b|^book (a|an|me)\b"#,
                    options: .regularExpression) != nil
    }

    static let days = #"today|tonight|tomorrow|this week|next week|this weekend|(?:on |this |next )?(?:monday|tuesday|wednesday|thursday|friday|saturday|sunday)"#
    static let things = #"meetings?|events?|appointments?|calls?|plans|anything|something|engagements?"#

    static func isNextRequest(_ lower: String) -> Bool {
        lower.range(of: #"\b(when|what)('?s| is| are)? (is |are )?my (next|upcoming) (\w+ )?(meeting|event|appointment|call)s?\b|\bnext (meeting|event|appointment)\b.*\?"#, options: .regularExpression) != nil
    }

    static func isReadRequest(_ lower: String) -> Bool {
        // "Do I have any meetings this week?", "any events tomorrow?", "what meetings do I have on Friday", "am I free tomorrow"
        if lower.range(of: #"\b(do i have|have i got|i have|is there|are there|any|what|which|how many)\b.*\b(\#(things))\b.*\b(\#(days)|coming up|scheduled|planned|in my (calendar|diary))\b"#, options: .regularExpression) != nil { return true }
        if lower.range(of: #"\b(what|which|how many|any) (\#(things))\b.*\b(do i have|have i got|are there)\b|\bam i (free|busy|available)\b|\bwhat('?s| is) (on|happening|planned|scheduled|coming up)\b.*\b(\#(days)|calendar|diary)\b"#, options: .regularExpression) != nil { return true }
        if isNextRequest(lower) { return true }
        if lower.range(of: #"\b(check|look at|see|read|show|open|go through)\b.*\b(calendar|diary|schedule|agenda)\b|\bmy (\w+ )?(calendar|diary|agenda)\b\??\s*$"#,
                       options: .regularExpression) != nil { return true }
        return lower.range(of: #"\b(what'?s|what is|what do i have|anything|am i (free|busy)|my (schedule|calendar|plans))\b.*\b(today|tonight|tomorrow|this week|next week|on (monday|tuesday|wednesday|thursday|friday|saturday|sunday)|calendar|diary|schedule|plans)\b"#,
                    options: .regularExpression) != nil
    }

    func parse(_ text: String) -> Request? {
        let lower = text.lowercased()
        if Self.isReadRequest(lower) && !Self.isAddRequest(lower) { return Self.isNextRequest(lower) ? .next : readRange(lower) }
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
        let calendarName = Self.calendarName(in: text)
        let title = Self.title(from: text, removing: ranges)

        let hasTime = lower.range(of: #"(\d\s?(am|pm)\b|\b\d{1,2}[:.]\d{2}\b|\bnoon\b|\bmidday\b|\bat \d{1,2}\b)"#, options: .regularExpression) != nil
        let vague = lower.range(of: #"\b(sometime|some time|at some point|next week|this week|soon|later)\b"#, options: .regularExpression)
        guard let d = date, hasTime, vague == nil || hasTime && date != nil && lower.contains(" at ") else {
            let hint = vague.map { String(lower[$0]) } ?? (date != nil ? "that day" : "")
            return .addNeedsTime(title: title, hint: hint, calendar: calendarName, day: vague == nil ? date : nil)
        }
        return .add(EventDraft(title: title, start: d, minutes: max(5, min(minutes, 24 * 60)), calendarName: calendarName))
    }

    private static let calendarPhrases = [
        #"(?i)\b(?:(?:on|in|to|into|using|with)\s+)?(?:my|the)\s+(?:([a-z0-9@.'-]+)\s+)?(?:calendar|diary)\b"#,
        #"(?i)\b(?:on|in|to|into|using|with)\s+(?:([a-z0-9@.'-]+)\s+)?(?:calendar|diary)\b"#,
    ]

    /// "on my Google calendar" → "google". nil when no particular calendar is named.
    static func calendarName(in text: String) -> String? {
        for p in calendarPhrases {
            guard let re = try? NSRegularExpression(pattern: p),
                  let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { continue }
            guard let r = Range(m.range(at: 1), in: text) else { return nil }
            let name = text[r].lowercased()
            return ["own", "main", "default", "phone", "iphone", "usual", "normal", "regular"].contains(name) ? nil : name
        }
        return nil
    }

    /// What the event is called: the request without its date, its "book a meeting" opening and any
    /// "on my Google calendar". "Book a meeting on my Google calendar for Friday 1pm" → "Meeting".
    static func title(from text: String, removing ranges: [Range<String.Index>]) -> String {
        var t = text
        for r in ranges.sorted(by: { $0.lowerBound > $1.lowerBound }) { t.replaceSubrange(r, with: " ") }
        for p in calendarPhrases { t = t.replacingOccurrences(of: p, with: " ", options: .regularExpression) }
        t = ReminderParser.title(from: t, removing: [])
        // The thing being booked, kept as a fallback title: "meeting", "appointment".
        var noun = "Event"
        let opening = #"(?i)\b(?:add|put|schedule|book|pencil in|write up|set up|create|make)\b(?: (?:an?|the|me))?(?: (event|meeting|appointment|call))?(?: (?:for|called))?"#
        if let re = try? NSRegularExpression(pattern: opening), let m = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) {
            if let r = Range(m.range(at: 1), in: t), t[r].lowercased() != "event" { noun = String(t[r]).capitalisedFirst }
            if let whole = Range(m.range, in: t) { t.replaceSubrange(whole, with: " ") }
        }
        t = t.replacingOccurrences(of: #"(?i)\bfor \d+ ?(min|mins|minutes|hour|hours|hr|hrs)\b"#, with: " ", options: .regularExpression)
        for _ in 0..<3 {
            t = t.replacingOccurrences(of: #"(?i)^\W*(for|on|at|to|in|into|called)\b"#, with: " ", options: .regularExpression)
            t = t.replacingOccurrences(of: #"(?i)\b(for|on|at|to|in|into|called)\W*$"#, with: " ", options: .regularExpression)
        }
        t = t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?;:-"))
        if t.isEmpty { return noun }
        // "Book a meeting with Sam" → "Meeting with Sam".
        if noun != "Event", t.range(of: #"(?i)^(with|about)\b"#, options: .regularExpression) != nil { return "\(noun) \(t)" }
        return t.capitalisedFirst
    }

    /// The calendar the user means by a word like "google" or "work".
    static func match(_ name: String, in all: [CalendarTarget]) -> CalendarTarget? {
        let n = name.lowercased()
        let words: [String] = switch n {
        case "google", "gmail": ["google", "gmail", "googlemail"]
        case "outlook", "microsoft", "exchange", "hotmail", "office": ["outlook", "exchange", "hotmail", "microsoft", "office", "live.com"]
        case "icloud", "apple": ["icloud"]
        default: [n]
        }
        func has(_ s: String) -> Bool { words.contains { s.lowercased().contains($0) } }
        if let exact = all.first(where: { $0.title.lowercased() == n }) { return exact }
        let inAccount = all.filter { has($0.account) }
        if !inAccount.isEmpty {
            // An account's main calendar is usually named after its email address.
            return inAccount.first(where: \.isDefault) ?? inAccount.first { $0.title.contains("@") } ?? inAccount[0]
        }
        return all.first { has($0.title) }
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
        if lower.contains("weekend") {
            let sat = cal.nextDate(after: today.addingTimeInterval(-1), matching: DateComponents(weekday: 7), matchingPolicy: .nextTime) ?? today
            return .read(from: sat, to: cal.date(byAdding: .day, value: 2, to: sat)!, label: "This weekend")
        }
        let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        if let i = weekdays.firstIndex(where: { lower.contains($0) }) {
            let start = cal.nextDate(after: today.addingTimeInterval(-1), matching: DateComponents(weekday: i + 1), matchingPolicy: .nextTime) ?? today
            return .read(from: start, to: cal.date(byAdding: .day, value: 1, to: start)!, label: "On \(weekdays[i].capitalized)")
        }
        return .read(from: now(), to: day(1), label: "Today")
    }

    /// "Friday 1 pm", said after Milo asked when: finishes the event it was asking about.
    private func answerToWaiting(_ text: String) -> Request? {
        guard let w = waiting, now().timeIntervalSince(w.asked) < 300, text.count < 60 else { return nil }
        let lower = text.lowercased()
        guard let m = DateText.detect(in: text, now: now(), calendar: cal).first,
              lower.range(of: #"(\d\s?(am|pm)\b|\b\d{1,2}[:.]\d{2}\b|\bnoon\b|\bmidday\b|\bat \d{1,2}\b)"#, options: .regularExpression) != nil else { return nil }
        var start = m.date
        let namesADay = lower.range(of: #"\b(today|tonight|tomorrow|monday|tuesday|wednesday|thursday|friday|saturday|sunday|\d{1,2}(st|nd|rd|th)|\d{1,2}/\d{1,2}|jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)"#, options: .regularExpression) != nil
        if let day = w.day, !namesADay {   // "1pm" after "book a meeting tomorrow": keep the day already given
            let t = cal.dateComponents([.hour, .minute], from: m.date)
            start = cal.date(bySettingHour: t.hour ?? 9, minute: t.minute ?? 0, second: 0, of: day) ?? m.date
        }
        return .add(EventDraft(title: w.title, start: start, calendarName: w.calendar))
    }

    // MARK: Chat

    /// A question Milo asked ("Which day and time?") that the next message may answer.
    private var waiting: (title: String, calendar: String?, day: Date?, asked: Date)?

    /// The last "what's on" answer, so "and tomorrow?" and "are you sure?" are understood.
    private var lastRead: (from: Date, to: Date, label: String, calendar: String?, at: Date)?

    /// "And tomorrow?", "what about Friday?", straight after a calendar answer.
    private func followUp(_ text: String) -> Request? {
        guard let last = lastRead, now().timeIntervalSince(last.at) < 300, text.count < 40 else { return nil }
        let lower = text.lowercased()
        if lower.range(of: #"^\W*(are you sure|really|you sure|check again|look again|double check)\b"#, options: .regularExpression) != nil {
            return .read(from: last.from, to: last.to, label: last.label)
        }
        guard lower.range(of: #"^\W*(and |what about |how about |then )?(the )?(\#(Self.days)|day after( tomorrow)?)\W*$"#, options: .regularExpression) != nil else { return nil }
        return readRange(lower)
    }

    /// Which calendars were looked at: "I looked at Home, Work and Gmail."
    private func looked(_ all: [CalendarTarget], only: CalendarTarget?) -> String {
        if let only { return " I looked only at \u{201C}\(only.display)\u{201D}." }
        guard !all.isEmpty else { return "" }
        let names = all.map(\.display)
        let shown = names.count > 6 ? names.prefix(6).joined(separator: ", ") + " and \(names.count - 6) more" : names.joined(separator: ", ")
        return " I looked at \(all.count == 1 ? "one calendar" : "\(all.count) calendars"): \(shown)."
    }

    func intercept(_ text: String) async -> Interception? {
        let fresh = parse(text)
        let again = fresh == nil ? followUp(text) : nil
        let request = fresh ?? again ?? answerToWaiting(text)
        let sure = again != nil && text.lowercased().range(of: #"sure|really|again|double"#, options: .regularExpression) != nil
        let named = fresh != nil ? Self.calendarName(in: text) : lastRead?.calendar
        waiting = nil
        guard let request else { return nil }
        switch request {
        case .addNeedsTime(let title, _, let name, let day):
            waiting = (title, name, day, now())
            return Interception(reply: day == nil ? "Which day and time for \u{201C}\(title)\u{201D}?" : "What time for \u{201C}\(title)\u{201D}?")
        case .add(var draft):
            var place = ""
            if let name = draft.calendarName {
                guard await calendar.requestAccess() else {
                    return Interception(reply: "I can't see your calendars. To let me, allow Milo full calendar access in the iPhone's Settings \u{2192} Milo \u{2192} Calendars.")
                }
                let all = calendar.writableCalendars()
                guard let target = Self.match(name, in: all) else {
                    let list = all.isEmpty ? "" : " I can add to: " + all.map(\.display).joined(separator: ", ") + "."
                    return Interception(reply: "I can't see a \u{201C}\(name.capitalisedFirst)\u{201D} calendar on this iPhone.\(list) To use another account's calendar, add the account in the iPhone's Settings \u{2192} Apps \u{2192} Calendar \u{2192} Calendar Accounts.")
                }
                draft.calendarID = target.id
                draft.calendarName = target.display
                place = " \u{00B7} \(target.display)"
            } else if calendar.hasAccess, let target = calendar.writableCalendars().first(where: \.isDefault) {
                place = " \u{00B7} \(target.display)"
            }
            let card = ActionCard(kind: .calendarEvent, title: draft.title,
                                  detail: "\(format(draft.start, "EEE d MMM, HH:mm")) for \(Self.duration(draft.minutes))\(place)",
                                  payload: ActionCard.payload(draft), primaryLabel: "Add to calendar",
                                  note: nil)
            return Interception(reply: "Shall I add this to your calendar?", context: MessageContext(card: card))
        case .next:
            guard await calendar.requestAccess() else { return Interception(reply: Self.noAccess) }
            let ahead = calendar.events(from: now(), to: cal.date(byAdding: .day, value: 60, to: now())!).filter { !$0.isAllDay }
            guard let e = ahead.first else { return Interception(reply: "Nothing is booked in the next two months.\(looked(calendar.allCalendars(), only: nil))") }
            return Interception(reply: "Your next one is \u{201C}\(e.title)\u{201D}, \(format(e.start, "EEEE d MMMM")) at \(format(e.start, "HH:mm")).")
        case .read(let from, let to, let label):
            guard await calendar.requestAccess() else { return Interception(reply: Self.noAccess) }
            let all = calendar.allCalendars()
            var only: CalendarTarget?
            if let named {
                guard let target = Self.match(named, in: all) else {
                    let list = all.isEmpty ? "" : " The calendars on this iPhone are: " + all.map(\.display).joined(separator: ", ") + "."
                    return Interception(reply: "I can't see a \u{201C}\(named.capitalisedFirst)\u{201D} calendar on this iPhone.\(list) To see another account's calendar, add the account in the iPhone's Settings \u{2192} Apps \u{2192} Calendar \u{2192} Calendar Accounts.")
                }
                only = target
            }
            lastRead = (from, to, label, named, now())
            let events = calendar.events(from: from, to: to).filter { only == nil || $0.calendarID == only?.id }
            guard !events.isEmpty else {
                return Interception(reply: "\(sure ? "Yes. " : "")\(label) your calendar is clear.\(looked(all, only: only))")
            }
            let multiDay = cal.dateComponents([.day], from: from, to: to).day ?? 1 > 1
            let several = Set(events.map(\.calendarID)).count > 1
            let lines = events.prefix(12).map { e -> String in
                let day = multiDay ? format(e.start, "EEE") + " " : ""
                let time = e.isAllDay ? "all day" : format(e.start, "HH:mm")
                return "\u{2022} \(day)\(time): \(e.title)\(several && !e.calendar.isEmpty ? " (\(e.calendar))" : "")"
            }
            let more = events.count > 12 ? "\n…and \(events.count - 12) more." : ""
            return Interception(reply: "\(sure ? "Yes. " : "")\(label) you have:\n" + lines.joined(separator: "\n") + more)
        }
    }

    static let noAccess = "I can't see your calendar. To let me, allow Milo full calendar access in the iPhone's Settings \u{2192} Milo \u{2192} Calendars."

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
