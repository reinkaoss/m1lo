import Foundation

/// Foundation's date detector, read against Milo's clock.
///
/// The detector always resolves "tomorrow" or "Friday" against the real date. When `now` is today
/// (always, in the app) its answers are used as they are. For any other `now` (tests, or a request
/// handled on a different day), relative days are worked out again from `now`, keeping the time of day.
enum DateText {
    struct Match {
        var date: Date
        var range: Range<String.Index>
        var duration: TimeInterval
    }

    static func detect(in text: String, now: Date, calendar: Calendar, realNow: Date = .now) -> [Match] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) else { return [] }
        return detector.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { m in
            guard let date = m.date, var r = Range(m.range, in: text) else { return nil }
            // The detector folds "lunch"/"dinner" into the date; keep them in the title.
            if let meal = text[r].range(of: #"(?i)^(breakfast|brunch|lunch|lunchtime|dinner|tea|supper)\s+"#, options: .regularExpression) {
                r = meal.upperBound..<r.upperBound
            }
            return Match(date: reanchor(date, phrase: String(text[r]).lowercased(), now: now, calendar: calendar, realNow: realNow),
                         range: r, duration: m.duration)
        }
    }

    static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

    static func reanchor(_ detected: Date, phrase: String, now: Date, calendar: Calendar, realNow: Date) -> Date {
        if calendar.isDate(now, inSameDayAs: realNow) { return detected }
        // An absolute date ("5 Dec", "12/03") means the same day whatever today is.
        if phrase.range(of: #"\b(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\b|\b\d{1,2}(st|nd|rd|th)\b|\b\d{1,2}/\d{1,2}"#,
                        options: .regularExpression) != nil { return detected }
        let today = calendar.startOfDay(for: now)
        let offset: Int
        if let i = weekdays.firstIndex(where: { phrase.contains($0) }) {
            let ahead = (i + 1 - calendar.component(.weekday, from: now) + 7) % 7
            offset = ahead == 0 ? 7 : ahead          // the detector reads today's own weekday as next week
        } else {
            offset = calendar.dateComponents([.day], from: calendar.startOfDay(for: realNow),
                                             to: calendar.startOfDay(for: detected)).day ?? 0
        }
        let time = calendar.dateComponents([.hour, .minute, .second], from: detected)
        guard let day = calendar.date(byAdding: .day, value: offset, to: today),
              let result = calendar.date(bySettingHour: time.hour ?? 0, minute: time.minute ?? 0, second: time.second ?? 0, of: day)
        else { return detected }
        return result
    }
}
