import Foundation

/// Understands "remind me to X at Y" deterministically. The model is only a fallback.
struct ReminderParser {
    enum Result: Equatable {
        /// Not a reminder request.
        case none
        /// A reminder with everything known. Still confirmed by the user before scheduling.
        case proposal(ReminderDraft)
        /// A day or a vague part of the day ("tomorrow morning") but no exact time: propose a time and ask.
        case needsTime(ReminderDraft, vague: String)
        /// A reminder with no date at all.
        case needsDate(title: String)
        /// The time given is in the past.
        case inPast(ReminderDraft)
    }

    var now: Date = .now
    var calendar: Calendar = .current

    static let vagueTimes: [(word: String, hour: Int)] = [
        ("first thing", 8), ("morning", 9), ("lunchtime", 12), ("lunch", 12), ("afternoon", 14),
        ("evening", 18), ("after work", 18), ("tonight", 20), ("night", 21), ("later", -1),
    ]

    static func isReminderRequest(_ text: String) -> Bool {
        let t = text.lowercased()
        return t.range(of: #"\b(remind me|(add|create|make|set|schedule|new|put)( me)? (a |an )?(new |quick )?(reminder|alarm)|reminder (for|to|at|in|about|on|that))\b"#,
                       options: .regularExpression) != nil
    }

    func parse(_ text: String) -> Result {
        guard Self.isReminderRequest(text) else { return .none }
        let lower = text.lowercased()
        let recurrence = Self.recurrence(in: lower)

        // Relative times ("in 20 minutes", "in 2 hours") first; the system detector misses some.
        var date: Date?
        var dateRanges: [Range<String.Index>] = []
        var relative = false
        if let r = text.range(of: Self.relativePattern, options: .regularExpression) {
            let phrase = text[r].lowercased()
            let n = phrase.range(of: #"\d+"#, options: .regularExpression).flatMap { Int(phrase[$0]) } ?? 1
            let minutes = phrase.contains("half") ? 30 : (phrase.range(of: #"\b(hr|hrs|hour|hours)\b|\dh\b"#, options: .regularExpression) != nil ? n * 60 : n)
            date = calendar.date(byAdding: .minute, value: minutes, to: now)
            dateRanges.append(r)
            relative = true
        }
        // Dates: Foundation's detector understands "tomorrow at 9", "Friday 3pm", "5 Dec".
        if date == nil {
            for m in DateText.detect(in: text, now: now, calendar: calendar) {
                if date == nil { date = m.date }
                dateRanges.append(m.range)
            }
        }
        // "at 11:30" with no am/pm: the detector sometimes picks the evening. Take the next one today,
        // or the daytime hour on another day.
        if let d = date, lower.range(of: #"(\d\s?(am|pm)\b|a\.m\.|p\.m\.|\b(noon|midday|midnight)\b|\bin \d)"#, options: .regularExpression) == nil,
           let t = Self.timeOnly(lower), t.hour >= 1, t.hour <= 12 {
            let morning = t.hour == 12 ? 12 : t.hour, evening = t.hour == 12 ? 12 : t.hour + 12
            let day = calendar.startOfDay(for: d)
            func on(_ h: Int) -> Date? { calendar.date(bySettingHour: h, minute: t.minute, second: 0, of: day) }
            if calendar.isDate(d, inSameDayAs: now) {
                date = [on(morning), on(evening)].compactMap { $0 }.first { $0 > now } ?? on(morning)
            } else {
                date = on(t.hour >= 7 ? morning : evening)
            }
        }
        let explicitTime = relative || lower.range(of: #"(\b\d{1,2}(:|\.)\d{2}\b|\b\d{1,2}\s?(am|pm)\b|\bnoon\b|\bmidday\b|\bmidnight\b|\bin \d+\s?(min|minute|minutes|mins|hour|hours|hr|hrs)\b|\bat \d{1,2}\b|\bhalf (past )?\d{1,2}\b|\bquarter (past|to) \d{1,2}\b)"#,
                                       options: .regularExpression) != nil
        let vague = Self.vagueTimes.first { lower.contains($0.word) }

        var title = Self.title(from: text, removing: dateRanges)
        if title.isEmpty, date != nil, explicitTime { title = "Reminder" }   // "remind me in 10 min": the time is enough
        guard !title.isEmpty else { return .needsDate(title: "") }

        // "every weekday at 8" may have no detectable date; anchor recurring reminders to today.
        if date == nil, recurrence != .none, explicitTime, let t = Self.timeOnly(lower) {
            date = calendar.date(bySettingHour: t.hour, minute: t.minute, second: 0, of: now)
        }
        guard var when = date else {
            if let vague, vague.hour >= 0, let d = calendar.date(bySettingHour: vague.hour, minute: 0, second: 0, of: now) {
                return .needsTime(ReminderDraft(title: title, date: d > now ? d : calendar.date(byAdding: .day, value: 1, to: d)!,
                                                recurrence: recurrence), vague: vague.word)
            }
            return .needsDate(title: title)
        }

        if !explicitTime {
            // A day without a time ("tomorrow", "on Friday", "tomorrow morning"): propose a time and ask.
            let hour = vague.map { $0.hour >= 0 ? $0.hour : 18 } ?? 9
            let proposed = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: when) ?? when
            return .needsTime(ReminderDraft(title: title, date: proposed, recurrence: recurrence), vague: vague?.word ?? "that day")
        }

        when = calendar.date(bySetting: .second, value: 0, of: when) ?? when
        if when <= now {
            // "at 9am" said at 10am means tomorrow, unless a specific past day was named.
            let namedDay = lower.range(of: #"\b(today|yesterday|monday|tuesday|wednesday|thursday|friday|saturday|sunday|\d{1,2}(st|nd|rd|th)?\s+(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec))"#,
                                       options: .regularExpression) != nil
            if !namedDay || recurrence != .none, calendar.isDate(when, inSameDayAs: now),
               let next = calendar.date(byAdding: .day, value: 1, to: when) {
                when = next
            } else if recurrence == .none {
                return .inPast(ReminderDraft(title: title, date: when, recurrence: recurrence))
            }
        }
        return .proposal(ReminderDraft(title: title, date: when, recurrence: recurrence))
    }

    /// "in 10 minutes", "in an hour", "in half an hour", "10min from now", "2 hours from now".
    static let relativePattern = #"(?i)\b(in (\d{1,3}|an?|half an)\s?(min|mins|minute|minutes|hr|hrs|hour|hours)|(\d{1,3}|an?|half an)\s?(min|mins|minute|minutes|hr|hrs|hour|hours) from now)\b"#

    /// "Hi, …", "Hey Milo, …", "…, Milo" add nothing to a title.
    static func withoutGreeting(_ text: String) -> String {
        var t = text
        for _ in 0..<2 {
            t = t.replacingOccurrences(of: #"(?i)^\s*(hi|hey|hello|hiya|ok|okay|so|right|yo|morning|evening)\b[\s,!.]*"#, with: "", options: .regularExpression)
            t = t.replacingOccurrences(of: #"(?i)^\s*milo\b[\s,!.:]*"#, with: "", options: .regularExpression)
        }
        return t.replacingOccurrences(of: #"(?i)[\s,]+milo[\s.!?]*$"#, with: "", options: .regularExpression)
    }

    static func recurrence(in lower: String) -> Recurrence {
        if lower.range(of: #"\b(every ?day|daily|each day|every morning|every evening|every night)\b"#, options: .regularExpression) != nil { return .daily }
        if lower.range(of: #"\b(every weekday|weekdays|each weekday|monday to friday|mon-fri)\b"#, options: .regularExpression) != nil { return .weekdays }
        if lower.range(of: #"\b(every|each) (week|monday|tuesday|wednesday|thursday|friday|saturday|sunday)\b|\bweekly\b"#, options: .regularExpression) != nil { return .weekly }
        if lower.range(of: #"\b(every|each) month\b|\bmonthly\b"#, options: .regularExpression) != nil { return .monthly }
        return .none
    }

    static func timeOnly(_ lower: String) -> (hour: Int, minute: Int)? {
        guard let r = lower.range(of: #"\b(\d{1,2})(?:[:.](\d{2}))?\s?(am|pm)?\b"#, options: .regularExpression) else { return nil }
        let s = String(lower[r])
        let digits = s.split { !$0.isNumber }.compactMap { Int($0) }
        guard var h = digits.first, h <= 23 else { return nil }
        let m = digits.count > 1 ? digits[1] : 0
        if s.contains("pm"), h < 12 { h += 12 }
        if s.contains("am"), h == 12 { h = 0 }
        return (h, min(m, 59))
    }

    /// "Remind me to call mum tomorrow at 9am please" → "Call mum".
    static func title(from text: String, removing dateRanges: [Range<String.Index>]) -> String {
        var t = text
        for r in dateRanges.sorted(by: { $0.lowerBound > $1.lowerBound }) { t.replaceSubrange(r, with: " ") }
        t = withoutGreeting(t)
        let patterns = [
            #"(?i)\b(can you |could you |please )?((add|create|make|set|schedule|new|put)( me)? (a |an )?(new |quick )?(reminder|alarm)( for me)?( to| for| about| that)?|remind me( to| about| that)?|reminder (to|for|about|that))\b"#,
            #"(?i)\b(every ?day|daily|each day|every weekday|weekdays|each weekday|monday to friday|weekly|monthly|(every|each) (week|month|monday|tuesday|wednesday|thursday|friday|saturday|sunday)s?)\b"#,
            #"(?i)\b(first thing|in the (morning|afternoon|evening)|this (morning|afternoon|evening)|tonight|at night|at lunch(time)?|after work|later( on)?)\b"#,
            #"(?i)\b(at|on|by|for|in)\s*$"#,
            #"(?i)\b(please|thanks|thank you)\b"#,
        ]
        for p in patterns { t = t.replacingOccurrences(of: p, with: " ", options: .regularExpression) }
        // Leftovers around the removed date: "at to water the plants", "take the bins out every".
        for _ in 0..<3 {
            t = t.replacingOccurrences(of: #"(?i)^\s*(at|on|by|for|in|to|about|that)\b"#, with: " ", options: .regularExpression)
            t = t.replacingOccurrences(of: #"(?i)\s+(every|each|at|on|by|for|in)\s*[.!?]?\s*$"#, with: " ", options: .regularExpression)
        }
        t = t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?;:-"))
        for _ in 0..<2 { t = t.replacingOccurrences(of: #"(?i)\s+(at|on|by|for|in)$"#, with: "", options: .regularExpression) }
        guard !t.isEmpty else { return "" }
        return t.prefix(1).uppercased() + t.dropFirst()
    }
}

/// Checks any proposed reminder in code, whoever proposed it.
enum ToolRequestValidator {
    enum Problem: Error, Equatable, LocalizedError {
        case emptyTitle, titleTooLong, inPast, tooFarAhead, unreadable
        var errorDescription: String? {
            switch self {
            case .emptyTitle: "What should the reminder say?"
            case .titleTooLong: "That reminder is too long; keep it under 120 characters."
            case .inPast: "That time has already passed."
            case .tooFarAhead: "Reminders can be at most two years ahead."
            case .unreadable: "I couldn't work out the reminder."
            }
        }
    }

    static func validate(_ d: ReminderDraft, now: Date = .now) -> [Problem] {
        var problems: [Problem] = []
        let title = d.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty { problems.append(.emptyTitle) }
        if title.count > 120 { problems.append(.titleTooLong) }
        if d.recurrence == .none && d.date <= now.addingTimeInterval(30) { problems.append(.inPast) }
        if d.date > now.addingTimeInterval(2 * 365 * 86_400) { problems.append(.tooFarAhead) }
        return problems
    }

    /// The model's proposal, as strict JSON: {"title": "...", "datetime": "2026-12-01T09:00", "recurrence": "none"}.
    static func parseModelProposal(_ output: String, calendar: Calendar = .current) -> ReminderDraft? {
        guard let start = output.firstIndex(of: "{"), let end = output.lastIndex(of: "}"), start < end,
              let data = String(output[start...end]).data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let title = json["title"] as? String, let stamp = json["datetime"] as? String else { return nil }
        let f = DateFormatter()
        f.calendar = calendar; f.timeZone = calendar.timeZone; f.locale = Locale(identifier: "en_US_POSIX")
        var date: Date?
        for format in ["yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm"] where date == nil {
            f.dateFormat = format; date = f.date(from: stamp)
        }
        guard let date else { return nil }
        let rec = (json["recurrence"] as? String).flatMap(Recurrence.init(rawValue:)) ?? .none
        return ReminderDraft(title: title.trimmingCharacters(in: .whitespacesAndNewlines), date: date, recurrence: rec)
    }

    /// Model and parser must agree to within two minutes; otherwise ask.
    static func agree(_ a: Date, _ b: Date) -> Bool { abs(a.timeIntervalSince(b)) <= 120 }
}
