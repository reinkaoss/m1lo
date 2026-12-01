import Foundation

// Shared with the widget extension: keep this file free of app-only types.

/// Milo's needs, each 0...100 (100 is best).
struct Needs: Codable, Equatable, Sendable {
    // Every need clamps itself to 0...100, however it's changed.
    var hunger: Double = 80 { didSet { hunger = Self.clamp(hunger) } }        // 100 = full
    var energy: Double = 80 { didSet { energy = Self.clamp(energy) } }
    var happiness: Double = 80 { didSet { happiness = Self.clamp(happiness) } }
    var cleanliness: Double = 80 { didSet { cleanliness = Self.clamp(cleanliness) } }
    static func clamp(_ v: Double) -> Double { min(max(v, 0), 100) }

    enum Kind: String, CaseIterable, Codable, Sendable {
        case hunger, energy, happiness, cleanliness
        var label: String {
            switch self {
            case .hunger: "Food"
            case .energy: "Energy"
            case .happiness: "Happiness"
            case .cleanliness: "Clean"
            }
        }
        var symbol: String {
            switch self {
            case .hunger: "fork.knife"
            case .energy: "bolt.fill"
            case .happiness: "heart.fill"
            case .cleanliness: "drop.fill"
            }
        }
    }

    subscript(_ k: Kind) -> Double {
        get { switch k { case .hunger: hunger; case .energy: energy; case .happiness: happiness; case .cleanliness: cleanliness } }
        set { switch k { case .hunger: hunger = newValue; case .energy: energy = newValue; case .happiness: happiness = newValue; case .cleanliness: cleanliness = newValue } }
    }

    /// The lowest need, and its value.
    var mostUrgent: (kind: Kind, value: Double) {
        Kind.allCases.map { ($0, self[$0]) }.min { $0.1 < $1.1 }!
    }
}

enum CareActivity: String, CaseIterable, Codable, Sendable {
    case feed, play, bathe, sleep, pet

    var label: String {
        switch self {
        case .feed: "Feed"
        case .play: "Play"
        case .bathe: "Bath"
        case .sleep: "Bed"
        case .pet: "Pet"
        }
    }
    var symbol: String {
        switch self {
        case .feed: "fork.knife"
        case .play: "gamecontroller.fill"
        case .bathe: "bathtub.fill"
        case .sleep: "moon.zzz.fill"
        case .pet: "hand.raised.fill"
        }
    }
    /// Minimum gap between uses, so needs can't be maxed out by tapping.
    var cooldown: TimeInterval {
        switch self {
        case .feed: 20 * 60
        case .play: 10 * 60
        case .bathe: 60 * 60
        case .sleep: 0
        case .pet: 30
        }
    }
}

/// Everything about Milo's wellbeing, stored as one value. Needs are worked out from timestamps,
/// so nothing has to run while the app is closed.
struct CareState: Codable, Equatable, Sendable {
    var needs = Needs()
    var updatedAt: Date
    var asleepSince: Date?
    var lastDone: [CareActivity: Date] = [:]

    var isAsleep: Bool { asleepSince != nil }

    /// Points per hour.
    static let decayPerHour: [Needs.Kind: Double] = [.hunger: 4, .energy: 3, .happiness: 2.5, .cleanliness: 2]
    static let sleepRecoveryPerHour: Double = 14
    /// Longest gap counted at once: a phone off for a week shouldn't leave Milo at zero for no reason,
    /// and a clock pushed forward can only skip so far.
    static let maxHoursCounted: Double = 36

    init(now: Date = .now) { updatedAt = now }

    /// Needs as they are at `now`. Time going backwards (a changed clock) counts as no time.
    func projected(to now: Date) -> CareState {
        var s = self
        let hours = min(max(now.timeIntervalSince(updatedAt) / 3600, 0), Self.maxHoursCounted)
        guard hours > 0 else { return s }   // no time, or the clock went backwards: nothing changes
        let slow = isAsleep ? 0.5 : 1.0
        for (k, rate) in Self.decayPerHour where !(k == .energy && isAsleep) {
            s.needs[k] -= rate * hours * slow
        }
        if isAsleep {
            s.needs.energy += Self.sleepRecoveryPerHour * hours
            if s.needs.energy >= 100 { s.asleepSince = nil }   // wakes up when rested
        }
        s.updatedAt = now
        return s
    }

    func remainingCooldown(_ a: CareActivity, now: Date) -> TimeInterval {
        guard let last = lastDone[a] else { return 0 }
        return max(0, a.cooldown - now.timeIntervalSince(last))
    }

    enum Outcome: Equatable { case done, tooSoon(TimeInterval), asleep, wokeUp, wentToSleep }

    /// Applies an activity at `now` (after bringing needs up to date).
    mutating func perform(_ a: CareActivity, now: Date) -> Outcome {
        self = projected(to: now)
        if a == .sleep {
            if isAsleep { asleepSince = nil; return .wokeUp }
            asleepSince = now
            return .wentToSleep
        }
        if isAsleep && a != .pet { return .asleep }
        let wait = remainingCooldown(a, now: now)
        guard wait == 0 else { return .tooSoon(wait) }
        switch a {
        case .feed: needs.hunger += 35; needs.happiness += 5; needs.cleanliness -= 5
        case .play: needs.happiness += 20; needs.energy -= 8; needs.hunger -= 4
        case .bathe: needs.cleanliness += 60; needs.happiness += 5
        case .pet: needs.happiness += 6
        case .sleep: break
        }
        lastDone[a] = now
        return .done
    }

    /// A finished mini-game's reward. `score` is clamped so games can't be farmed.
    mutating func reward(happiness: Double, hunger: Double = 0, now: Date) {
        self = projected(to: now)
        needs.happiness += min(max(happiness, 0), 30)
        needs.hunger += min(max(hunger, 0), 20)
        needs.energy -= 5
        lastDone[.play] = now
    }

    enum Mood: String, Codable, Sendable { case happy, content, hungry, tired, grubby, lonely, asleep }

    func mood(at now: Date, calendar: Calendar = .current) -> Mood {
        let s = projected(to: now)
        if s.isAsleep { return .asleep }
        let low = s.needs.mostUrgent
        if low.value < 30 {
            switch low.kind {
            case .hunger: return .hungry
            case .energy: return .tired
            case .cleanliness: return .grubby
            case .happiness: return .lonely
            }
        }
        let hour = calendar.component(.hour, from: now)
        if (hour >= 22 || hour < 6) && s.needs.energy < 60 { return .tired }
        return Needs.Kind.allCases.allSatisfy { s.needs[$0] >= 70 } ? .happy : .content
    }
}

extension CareState.Mood {
    var label: String {
        switch self {
        case .happy: "Happy"
        case .content: "Content"
        case .hungry: "Hungry"
        case .tired: "Sleepy"
        case .grubby: "Grubby"
        case .lonely: "Missed you"
        case .asleep: "Asleep"
        }
    }
}

/// What the app shares with the Home Screen widget, via the App Group container.
struct WidgetSnapshot: Codable, Equatable, Sendable {
    var name: String
    var state: CareState
    /// File name of the rendered Milo image in the same folder.
    var imageFile: String
    var writtenAt: Date

    static let appGroup = "group.uk.victor.milo"
    static let fileName = "widget.json"

    static var folder: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) }

    static func read(from folder: URL? = folder) -> WidgetSnapshot? {
        guard let folder, let data = try? Data(contentsOf: folder.appending(path: fileName)) else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }
}
