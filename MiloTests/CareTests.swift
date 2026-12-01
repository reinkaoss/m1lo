import CharacterEngine
import Foundation
import Testing
@testable import Milo

private let london: Calendar = {
    var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/London")!; return c
}()
private let noon = london.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 12))!
private func hours(_ h: Double, from d: Date = noon) -> Date { d.addingTimeInterval(h * 3600) }

struct CareModelTests {
    @Test func needsFallOverTimeWithNothingRunning() {
        let s = CareState(now: noon)
        let later = s.projected(to: hours(10))
        #expect(later.needs.hunger == 80 - 40 && later.needs.energy == 80 - 30)
        #expect(later.needs.happiness == 80 - 25 && later.needs.cleanliness == 80 - 20)
        #expect(later.updatedAt == hours(10))
    }

    @Test func aDayAwayIsCountedCorrectlyAndNeverBelowZero() {
        let s = CareState(now: noon)
        let tomorrow = s.projected(to: hours(24))
        #expect(tomorrow.needs.hunger == 0)                       // 80 - 96, clamped
        #expect(tomorrow.needs.cleanliness == 80 - 48)
        let week = s.projected(to: hours(24 * 7))
        #expect(week.needs == s.projected(to: hours(CareState.maxHoursCounted)).needs)   // long gaps are capped
    }

    @Test func clocksGoingBackwardsChangeNothing() {
        let s = CareState(now: noon)
        #expect(s.projected(to: hours(-5)).needs == s.needs)
    }

    @Test func timeZonesAndDaylightSavingDoNotChangeNeeds() {
        // Needs use absolute time, so travelling or a clock change can't skip or repeat an hour.
        let march = london.date(from: DateComponents(year: 2026, month: 3, day: 28, hour: 23))!
        let s = CareState(now: march)
        let after = s.projected(to: march.addingTimeInterval(10 * 3600))   // across the spring change
        #expect(after.needs.hunger == 80 - 40)
    }

    @Test func activitiesHelpAndHaveCooldowns() {
        var s = CareState(now: noon)
        s.needs.hunger = 30
        #expect(s.perform(.feed, now: noon) == .done)
        #expect(s.needs.hunger == 65)
        if case .tooSoon(let wait) = s.perform(.feed, now: hours(0.1)) { #expect(wait > 0 && wait <= 20 * 60) }
        else { Issue.record("feeding twice wasn't refused") }
        #expect(s.perform(.feed, now: hours(0.5)) == .done)
    }

    @Test func sleepingRestoresEnergyAndWakesWhenRested() {
        var s = CareState(now: noon)
        s.needs.energy = 20
        #expect(s.perform(.sleep, now: noon) == .wentToSleep)
        #expect(s.perform(.feed, now: hours(1)) == .asleep)
        let morning = s.projected(to: hours(8))
        #expect(!morning.isAsleep && morning.needs.energy == 100)
        #expect(morning.needs.hunger > s.needs.hunger - 4 * 8)     // slower while asleep
    }

    @Test func moodFollowsTheLowestNeed() {
        var s = CareState(now: noon)
        #expect(s.mood(at: noon, calendar: london) == .happy)
        s.needs.hunger = 20
        #expect(s.mood(at: noon, calendar: london) == .hungry)
        s.needs.hunger = 90; s.needs.cleanliness = 10
        #expect(s.mood(at: noon, calendar: london) == .grubby)
        var night = CareState(now: noon); night.needs.energy = 50
        #expect(night.mood(at: london.date(bySettingHour: 23, minute: 0, second: 0, of: noon)!, calendar: london) == .tired)
    }

    @Test func needsNeverGoAbove100() {
        var s = CareState(now: noon)
        _ = s.perform(.feed, now: noon); _ = s.perform(.bathe, now: noon)
        #expect(s.needs.hunger == 100 && s.needs.cleanliness == 100)
    }

    @Test func gameRewardsAreCapped() {
        var s = CareState(now: noon)
        s.needs.happiness = 10
        s.reward(happiness: 500, hunger: 500, now: noon)
        #expect(s.needs.happiness == 40 && s.needs.hunger == 100)
    }
}

struct GameTests {
    @Test func snackCatchScoresCatchesAndSocks() {
        var g = SnackCatchGame(seed: 1)
        var steps = 0
        while !g.isOver && steps < 10_000 {
            if let next = g.items.max(by: { $0.y < $1.y }) { g.miloX = next.isSock ? (next.x > 0.5 ? 0.1 : 0.9) : next.x }
            g.step(1.0 / 60); steps += 1
        }
        #expect(g.isOver && g.timeLeft == 0)
        #expect(g.snacks > 10)              // a perfect player catches plenty
        #expect(g.socks == 0)               // and dodges every sock
        #expect(g.reward.happiness <= 30 && g.reward.hunger <= 20)
    }

    @Test func snackCatchIsDeterministicForASeed() {
        var a = SnackCatchGame(seed: 9), b = SnackCatchGame(seed: 9)
        for _ in 0..<300 { a.step(0.05); b.step(0.05) }
        #expect(a.items == b.items && a.score == b.score)
    }

    @Test func peekabooTracksMiloThroughTheShuffle() {
        var g = PeekabooGame(seed: 3)
        let start = g.miloSlot
        let swaps = g.startShuffle()
        #expect(swaps.count == 4 && swaps.allSatisfy { $0.0 != $0.1 })
        var expected = start
        for s in swaps {
            g.applySwap(s)
            if expected == s.0 { expected = s.1 } else if expected == s.1 { expected = s.0 }
        }
        g.finishShuffle()
        #expect(g.miloSlot == expected)
        let picked = g.choose(slot: (expected + 1) % 3)
        #expect(!picked)
        #expect(g.phase == .lost && g.reward == 0)
    }

    @Test func peekabooGetsFasterAndRewardsRounds() {
        var g = PeekabooGame(seed: 4)
        let first = g.swapDuration
        for _ in 0..<6 {
            for s in g.startShuffle() { g.applySwap(s) }
            g.finishShuffle()
            let right = g.choose(slot: g.miloSlot)
            #expect(right)
            g.nextRound()
        }
        #expect(g.round == 7 && g.swapDuration < first && g.swapDuration >= 0.18)
        #expect(g.swapCount == 16)
    }
}

@MainActor
struct CareStoreTests {
    private func store(_ center: FakeNotifications = FakeNotifications(), clock: @escaping () -> Date = { noon },
                       defaults: UserDefaults = UserDefaults(suiteName: UUID().uuidString)!, db: AppDatabase? = nil,
                       widget: URL? = nil) throws -> CareStore {
        CareStore(db: try db ?? AppDatabase.inMemory(), center: center, defaults: defaults, calendar: london, widgetFolder: widget, now: clock)
    }

    @Test func stateIsSavedAndSurvivesRestart() throws {
        let db = try AppDatabase.inMemory()
        let s = try store(db: db)
        s.perform(.bathe)
        let again = try store(db: db)
        #expect(again.state == s.state)
        #expect(again.state.lastDone[.bathe] == noon)
    }

    @Test func nudgesRespectQuietHoursAndOncePerDay() throws {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        var now = london.date(bySettingHour: 18, minute: 0, second: 0, of: noon)!
        let s = try store(clock: { now }, defaults: defaults)
        // Hunger falls below 25 about 14 hours after 18:00 at full decay; that's 08:00, the end of quiet hours.
        let next = try #require(s.nextNudge())
        #expect(next.kind == .hunger)
        #expect(!s.isQuiet(london.component(.hour, from: next.date)))
        // Already nudged that day: moves to the next morning.
        defaults.set(next.date, forKey: "careLastNudgeDay")
        let later = try #require(s.nextNudge())
        #expect(!london.isDate(later.date, inSameDayAs: next.date))
        now = noon
        s.nudges = false
        #expect(s.nextNudge() == nil)
    }

    @Test func retiredCareClearsOldNotificationsWithoutSchedulingMore() async throws {
        let center = FakeNotifications()
        try await center.add(id: CareStore.nudgeID, title: "Milo", body: "Old care nudge", components: DateComponents(hour: 9), repeats: false)
        let s = try store(center)
        await s.scheduleNudge()
        #expect(center.pending.isEmpty)
        s.nudges = false
        await s.scheduleNudge()
        #expect(center.pending.isEmpty)
    }

    @Test func widgetSnapshotIsWrittenAndReadable() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "widget-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let s = try store(widget: folder)
        s.updateWidget(name: "Biscuit", appearance: .default)
        let snap = try #require(WidgetSnapshot.read(from: folder))
        #expect(snap.name == "Biscuit" && snap.state.needs == s.current.needs)
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: snap.imageFile).path))
    }

    /// Milo's mood stays on Home and in the widget; chat answers plainly, without mood lines.
    @Test func moodIsKeptOutOfTheChatPrompt() async throws {
        let provider = ScriptedProvider()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let app = AppModel(db: try AppDatabase.inMemory(), models: ModelController(library: nil, practice: provider, defaults: defaults),
                           defaults: defaults, notifications: FakeNotifications(), safetyDirectory: nil)
        var s = app.care.state; s.needs.hunger = 5
        app.care.reward(happiness: 0)   // saves; then force hunger low via a direct write
        try app.db!.saveCareState(s); app.care.reload()
        app.chat.send("How are you?")
        try await Task.sleep(for: .milliseconds(50))
        #expect(provider.prompts.last?.system.contains("hungry") == false)
        #expect(provider.prompts.last?.system.contains("pixel") == false)
        provider.finish(); await app.chat.waitUntilIdle()
    }
}
