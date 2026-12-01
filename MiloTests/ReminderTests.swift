import Foundation
import Testing
@testable import Milo

/// Records what would be scheduled, instead of touching the real notification centre.
final class FakeNotifications: NotificationScheduling, @unchecked Sendable {
    struct Added: Equatable { var id: String; var title: String; var components: DateComponents; var repeats: Bool }
    private let lock = NSLock()
    private var _pending: [Added] = []
    var allowed = true
    var pending: [Added] { lock.withLock { _pending } }

    func requestAuthorization() async -> Bool { allowed }
    func add(id: String, title: String, body: String, components: DateComponents, repeats: Bool) async throws {
        lock.withLock { _pending.removeAll { $0.id == id }; _pending.append(Added(id: id, title: title, components: components, repeats: repeats)) }
    }
    func pendingIDs() async -> [String] { pending.map(\.id) }
    func removePending(ids: [String]) async { lock.withLock { _pending.removeAll { ids.contains($0.id) } } }
}

private let london: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Europe/London")!
    c.locale = Locale(identifier: "en_GB")
    return c
}()

/// Monday 30 November 2026, 10:00 in London.
private let monday10am = london.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 10, minute: 0))!
private func at(_ d: Int, _ h: Int, _ m: Int = 0, month: Int = 11, year: Int = 2026) -> Date {
    london.date(from: DateComponents(year: year, month: month, day: d, hour: h, minute: m))!
}

struct ReminderParserTests {
    let parser = ReminderParser(now: monday10am, calendar: london)

    @Test func clearRequestsBecomeProposals() {
        #expect(parser.parse("Remind me to call Mum tomorrow at 9am") == .proposal(.init(title: "Call Mum", date: at(1, 9, month: 12))))
        #expect(parser.parse("remind me in 20 minutes to check the oven") == .proposal(.init(title: "Check the oven", date: at(30, 10, 20))))
        #expect(parser.parse("Remind me to take the bins out every Tuesday at 7pm")
                == .proposal(.init(title: "Take the bins out", date: at(1, 19, month: 12), recurrence: .weekly)))
        #expect(parser.parse("Can you remind me to stretch every weekday at 11:30?")
                == .proposal(.init(title: "Stretch", date: at(30, 11, 30), recurrence: .weekdays)))
    }

    @Test func aTimeThatHasPassedTodayMeansTomorrow() {
        #expect(parser.parse("remind me at 9am to water the plants") == .proposal(.init(title: "Water the plants", date: at(1, 9, month: 12))))
    }

    @Test func vagueTimesAskInsteadOfGuessing() {
        guard case .needsTime(let d, let vague) = parser.parse("Remind me tomorrow morning to buy milk") else { Issue.record("not needsTime"); return }
        #expect(d.title == "Buy milk" && d.date == at(1, 9, month: 12) && vague == "morning")
        guard case .needsTime(let e, _) = parser.parse("remind me to book the dentist on Friday") else { Issue.record("not needsTime"); return }
        #expect(e.title == "Book the dentist" && e.date == at(4, 9, month: 12))
    }

    @Test func missingDatesAndPastDates() {
        #expect(parser.parse("remind me to call Sam") == .needsDate(title: "Call Sam"))
        if case .inPast = parser.parse("remind me yesterday at 3pm to pay rent") {} else { Issue.record("past date accepted") }
        #expect(parser.parse("what's the weather like tomorrow at 9am?") == .none)
    }

    @Test func modelProposalsAreParsedStrictly() {
        #expect(ToolRequestValidator.parseModelProposal(#"{"title": "Feed cat", "datetime": "2026-12-01T08:15", "recurrence": "daily"}"#, calendar: london)
                == ReminderDraft(title: "Feed cat", date: at(1, 8, 15, month: 12), recurrence: .daily))
        #expect(ToolRequestValidator.parseModelProposal(#"{"title": "Feed cat", "datetime": "tomorrow"}"#, calendar: london) == nil)
        #expect(ToolRequestValidator.parseModelProposal("I can't do that", calendar: london) == nil)
        #expect(ToolRequestValidator.agree(at(1, 9), at(1, 9, 1)))
        #expect(!ToolRequestValidator.agree(at(1, 9), at(1, 10)))
    }

    @Test func validatorChecksEverything() {
        #expect(ToolRequestValidator.validate(.init(title: " ", date: at(1, 9, month: 12)), now: monday10am) == [.emptyTitle])
        #expect(ToolRequestValidator.validate(.init(title: "x", date: at(30, 9)), now: monday10am) == [.inPast])
        #expect(ToolRequestValidator.validate(.init(title: "x", date: at(1, 9, year: 2029)), now: monday10am) == [.tooFarAhead])
        #expect(ToolRequestValidator.validate(.init(title: String(repeating: "a", count: 121), date: at(1, 9, month: 12)), now: monday10am) == [.titleTooLong])
    }
}

struct ReminderSchedulingTests {
    @Test func notificationsUseWallClockComponents() async {
        let fake = FakeNotifications()
        let s = ReminderScheduler(center: fake, calendar: london)
        let once = Reminder(id: UUID(), title: "Dentist", notes: "", anchor: at(1, 9, month: 12), recurrence: .none, completed: false, createdAt: monday10am)
        let weekdays = Reminder(id: UUID(), title: "Stretch", notes: "", anchor: at(30, 11, 30), recurrence: .weekdays, completed: false, createdAt: monday10am)
        let done = Reminder(id: UUID(), title: "Old", notes: "", anchor: at(1, 9, month: 12), recurrence: .none, completed: true, createdAt: monday10am)
        #expect(await s.reschedule([once, weekdays, done], now: monday10am) == 6)
        let p = fake.pending
        let dentist = p.first { $0.title == "Dentist" }!
        #expect(dentist.components == DateComponents(year: 2026, month: 12, day: 1, hour: 9, minute: 0) && !dentist.repeats)
        #expect(dentist.components.timeZone == nil)   // follows the phone's local time
        #expect(Set(p.filter { $0.title == "Stretch" }.compactMap(\.components.weekday)) == [2, 3, 4, 5, 6])
    }

    @Test func rescheduleRepairsDriftAndKeepsWithinIOSLimits() async {
        let fake = FakeNotifications()
        try? await fake.add(id: "milo.reminder.stale", title: "Stale", body: "", components: DateComponents(), repeats: false)
        try? await fake.add(id: "milo.expiry", title: "Other", body: "", components: DateComponents(), repeats: false)
        let s = ReminderScheduler(center: fake, calendar: london)
        let many = (0..<100).map { i in
            Reminder(id: UUID(), title: "R\(i)", notes: "", anchor: monday10am.addingTimeInterval(Double(i + 1) * 3600),
                     recurrence: .none, completed: false, createdAt: monday10am)
        }
        await s.reschedule(many, now: monday10am)
        #expect(!fake.pending.contains { $0.id == "milo.reminder.stale" })
        #expect(fake.pending.contains { $0.id == "milo.expiry" })                   // not Milo's reminders: untouched
        #expect(fake.pending.filter { $0.id.hasPrefix(ReminderScheduler.prefix) }.count == ReminderScheduler.limit)
        #expect(fake.pending.contains { $0.title == "R0" } && !fake.pending.contains { $0.title == "R99" })  // soonest first
    }

    @Test func repeatsSurviveTheClocksGoingForward() {
        // 08:30 daily, around the UK spring change (29 March 2026).
        let r = Reminder(id: UUID(), title: "Pills", notes: "", anchor: at(1, 8, 30, month: 3), recurrence: .daily, completed: false, createdAt: .distantPast)
        let next = r.nextFire(after: at(28, 9, month: 3), calendar: london)!
        #expect(london.dateComponents([.day, .hour, .minute], from: next) == DateComponents(day: 29, hour: 8, minute: 30))
        // And it's still 08:30 local the day after, though UTC moved by an hour.
        let after = r.nextFire(after: next, calendar: london)!
        #expect(london.dateComponents([.day, .hour, .minute], from: after) == DateComponents(day: 30, hour: 8, minute: 30))
        #expect(after.timeIntervalSince(next) == 86_400)
    }
}

@MainActor
struct ReminderStoreTests {
    @Test func chatProposesThenSchedulesOnlyAfterTheTap() async throws {
        let fake = FakeNotifications()
        let db = try AppDatabase.inMemory()
        let store = ReminderStore(db: db, provider: ScriptedProvider(), center: fake, calendar: london, signingExpiry: nil, now: { monday10am })
        let reply = try #require(await store.intercept("Remind me to call Mum tomorrow at 6pm"))
        let card = try #require(reply.context?.card)
        #expect(card.kind == .reminder && card.title == "Call Mum" && card.detail == "Tomorrow at 18:00")
        #expect(store.reminders.isEmpty && fake.pending.isEmpty)        // nothing until confirmed

        let (status, note) = await store.accept(card)
        #expect(status == .done && note == "Set for tomorrow at 18:00")
        #expect(store.reminders.map(\.title) == ["Call Mum"])
        await store.rescheduleAll()
        #expect(fake.pending.map(\.title) == ["Call Mum"])
    }

    @Test func deniedNotificationsFailClearly() async throws {
        let fake = FakeNotifications(); fake.allowed = false
        let store = ReminderStore(db: try AppDatabase.inMemory(), provider: ScriptedProvider(), center: fake, calendar: london,
                                  signingExpiry: nil, now: { monday10am })
        let card = try #require(await store.intercept("remind me to stretch at 3pm")?.context?.card)
        let (status, note) = await store.accept(card)
        #expect(status == .failed && note?.contains("Notifications are off") == true)
        #expect(store.reminders.isEmpty)
    }

    @Test func noDateAsksAndAnyModelGuessIsValidated() async throws {
        let provider = ScriptedProvider()
        let store = ReminderStore(db: try AppDatabase.inMemory(), provider: provider, center: FakeNotifications(), calendar: london,
                                  signingExpiry: nil, now: { monday10am })
        let pending = Task { await store.intercept("remind me to renew my passport") }
        for _ in 0..<30 { await Task.yield() }
        provider.token(#"{"title": "Renew passport", "datetime": ""}"#); provider.finish()
        let reply = await pending.value
        #expect(reply?.context?.card == nil)
        #expect(reply?.reply.contains("When should I remind you to renew my passport") == true)
    }

    @Test func completingAndDeletingClearNotifications() async throws {
        let fake = FakeNotifications()
        let store = ReminderStore(db: try AppDatabase.inMemory(), provider: ScriptedProvider(), center: fake, calendar: london,
                                  signingExpiry: nil, now: { monday10am })
        let r = try #require(store.add(.init(title: "Bins", date: at(1, 19, month: 12), recurrence: .weekly)))
        await store.rescheduleAll()
        #expect(fake.pending.count == 1)
        store.setCompleted(r, true); await store.rescheduleAll()
        #expect(fake.pending.isEmpty && store.completed.count == 1)
        store.delete(store.completed[0]); await store.rescheduleAll()
        #expect(store.reminders.isEmpty)
    }

    @Test func expiryWarningIsScheduledTheDayBefore() async throws {
        let fake = FakeNotifications()
        let expiry = at(4, 15, month: 12)
        let store = ReminderStore(db: try AppDatabase.inMemory(), provider: ScriptedProvider(), center: fake, calendar: london,
                                  signingExpiry: expiry, now: { monday10am })
        #expect(store.daysUntilExpiry == 4)
        await store.rescheduleAll()
        let warning = try #require(fake.pending.first { $0.id == "milo.expiry" })
        #expect(warning.components == DateComponents(year: 2026, month: 12, day: 3, hour: 10, minute: 0))
    }

    @Test func provisioningProfileExpiryIsRead() {
        let plist = """
            <?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0"><dict><key>ExpirationDate</key><date>2026-12-07T10:00:00Z</date></dict></plist>
            """
        let wrapped = Data([0x30, 0x82, 0x01]) + Data(plist.utf8) + Data([0x00, 0xA0])   // signed-container bytes around it
        #expect(SigningInfo.expiry(fromProfile: wrapped) == ISO8601DateFormatter().date(from: "2026-12-07T10:00:00Z"))
        #expect(SigningInfo.expiry(fromProfile: Data("garbage".utf8)) == nil)
    }
}

@MainActor
struct ReminderConcurrencyTests {
    @Test func quickSuccessiveEditsKeepEveryNotification() async throws {
        let fake = FakeNotifications()
        let store = ReminderStore(db: try AppDatabase.inMemory(), provider: ScriptedProvider(), center: fake, calendar: london,
                                  signingExpiry: nil, now: { monday10am })
        for i in 0..<10 { store.add(.init(title: "R\(i)", date: at(1, 9 + i, month: 12))) }   // each starts its own reschedule
        await store.rescheduleAll()
        #expect(fake.pending.filter { $0.id.hasPrefix(ReminderScheduler.prefix) }.count == 10)
    }
}
