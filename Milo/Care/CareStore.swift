import CharacterEngine
import Foundation
import GRDB
import Observation
import UIKit
import WidgetKit

extension AppDatabase {
    func careState() throws -> CareState? {
        try writer.read { db in
            guard let json = try String.fetchOne(db, sql: "SELECT state FROM care WHERE id = 1") else { return nil }
            return try? JSONDecoder().decode(CareState.self, from: Data(json.utf8))
        }
    }
    func saveCareState(_ s: CareState) throws {
        let json = String(data: try JSONEncoder().encode(s), encoding: .utf8) ?? "{}"
        try writer.write { db in
            try db.execute(sql: "INSERT INTO care (id, state) VALUES (1, ?) ON CONFLICT(id) DO UPDATE SET state = excluded.state",
                           arguments: [json])
        }
    }
}

/// Looking after Milo: needs, activities, mini-game rewards, gentle nudges and the widget snapshot.
@MainActor @Observable
final class CareStore {
    private(set) var state: CareState
    /// The latest activity, for a short animation on Home.
    private(set) var lastOutcome: (activity: CareActivity, outcome: CareState.Outcome, at: Date)?
    var problem: String?

    /// Optional reminders to look after Milo: at most one a day, never in quiet hours.
    var nudges: Bool { didSet { defaults.set(nudges, forKey: "careNudges"); Task { await scheduleNudge() } } }
    var quietStart: Int { didSet { defaults.set(quietStart, forKey: "careQuietStart") } }
    var quietEnd: Int { didSet { defaults.set(quietEnd, forKey: "careQuietEnd") } }

    private let db: AppDatabase?
    private let center: any NotificationScheduling
    private let defaults: UserDefaults
    private let now: () -> Date
    let calendar: Calendar
    private let widgetFolder: URL?
    static let nudgeID = "milo.care"

    init(db: AppDatabase?, center: any NotificationScheduling, defaults: UserDefaults = .standard, calendar: Calendar = .current,
         widgetFolder: URL? = WidgetSnapshot.folder, now: @escaping () -> Date = { .now }) {
        self.db = db
        self.center = center
        self.defaults = defaults
        self.calendar = calendar
        self.widgetFolder = widgetFolder
        self.now = now
        state = (try? db?.careState()) ?? CareState(now: now())
        nudges = defaults.object(forKey: "careNudges") as? Bool ?? true
        quietStart = defaults.object(forKey: "careQuietStart") as? Int ?? 21
        quietEnd = defaults.object(forKey: "careQuietEnd") as? Int ?? 8
    }

    func reload() {
        state = (try? db?.careState()) ?? CareState(now: now())
    }

    /// Needs right now.
    var current: CareState { state.projected(to: now()) }
    var mood: CareState.Mood { state.mood(at: now(), calendar: calendar) }

    var expression: CharacterExpression {
        if let last = lastOutcome, now().timeIntervalSince(last.at) < 2.5, last.outcome == .done {
            return last.activity == .bathe ? .surprised : .happy
        }
        switch mood {
        case .happy: return .happy
        case .content: return .idle
        case .hungry, .grubby, .lonely: return .sad
        case .tired, .asleep: return .sleepy
        }
    }

    // MARK: Activities

    @discardableResult
    func perform(_ a: CareActivity) -> CareState.Outcome {
        var s = state
        let outcome = s.perform(a, now: now())
        state = s
        lastOutcome = (a, outcome, now())
        save()
        return outcome
    }

    func reward(happiness: Double, hunger: Double = 0) {
        var s = state
        s.reward(happiness: happiness, hunger: hunger, now: now())
        state = s
        lastOutcome = (.play, .done, now())
        save()
    }

    private func save() {
        do { try db?.saveCareState(state) } catch { problem = error.localizedDescription }
        Task { await scheduleNudge() }
    }

    /// For Siri: "Milo's feeling happy." / "Milo's a bit hungry; maybe a snack?"
    func statusSentence(name: String) -> String {
        switch mood {
        case .happy: "\(name)'s feeling happy and well looked after."
        case .content: "\(name)'s doing fine."
        case .hungry: "\(name)'s a bit hungry. Maybe a snack?"
        case .tired: "\(name)'s sleepy."
        case .grubby: "\(name) could do with a bath."
        case .lonely: "\(name) misses you."
        case .asleep: "\(name)'s asleep. Shh."
        }
    }

    // MARK: Nudges

    /// When to nudge next: the first time within a day that the most urgent need drops below 25,
    /// moved out of quiet hours, and not on a day that already had a nudge. nil if none is needed.
    func nextNudge() -> (date: Date, kind: Needs.Kind)? {
        guard nudges else { return nil }
        let start = now()
        var s = state.projected(to: start)
        if s.isAsleep { s = s.projected(to: start) }
        for halfHours in 1...48 {
            let t = start.addingTimeInterval(Double(halfHours) * 1800)
            let p = state.projected(to: t)
            let low = p.needs.mostUrgent
            guard low.value < 25, !p.isAsleep else { continue }
            var when = t
            let hour = calendar.component(.hour, from: when)
            if isQuiet(hour) {
                when = calendar.nextDate(after: when, matching: DateComponents(hour: quietEnd, minute: 0), matchingPolicy: .nextTime) ?? when
            }
            if let last = defaults.object(forKey: "careLastNudgeDay") as? Date, calendar.isDate(last, inSameDayAs: when) {
                guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: when)),
                      let morning = calendar.date(bySettingHour: max(quietEnd, 9), minute: 0, second: 0, of: tomorrow) else { return nil }
                when = morning
            }
            return (when, low.kind)
        }
        return nil
    }

    func isQuiet(_ hour: Int) -> Bool {
        quietStart > quietEnd ? (hour >= quietStart || hour < quietEnd) : (hour >= quietStart && hour < quietEnd)
    }

    func scheduleNudge() async {
        await center.removePending(ids: [Self.nudgeID])
        // Care has been retired. Also clears notifications from older installs.

    }

    // MARK: Widget

    /// Writes Milo's picture and state where the widget can read them, then asks the widget to refresh.
    func updateWidget(name: String, appearance: CharacterAppearance) {
        guard let folder = widgetFolder else { return }
        let image = "milo.png"
        if let png = CharacterScene.snapshot(appearance: appearance).pngData() {
            try? png.write(to: folder.appending(path: image), options: .completeFileProtectionUntilFirstUserAuthentication)
        }
        let snap = WidgetSnapshot(name: name, state: current, imageFile: image, writtenAt: now())
        if let data = try? JSONEncoder().encode(snap) {
            try? data.write(to: folder.appending(path: WidgetSnapshot.fileName), options: .completeFileProtectionUntilFirstUserAuthentication)
        }
        WidgetCenter.shared.reloadAllTimelines()
    }
}
