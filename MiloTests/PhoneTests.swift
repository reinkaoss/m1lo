import Foundation
import Testing
import UIKit
@testable import Milo

@MainActor
final class FakeCalendar: CalendarStoring {
    var allowed = true
    var asked = 0
    var stored: [CalendarEventInfo] = []
    var added: [EventDraft] = []
    var hasAccess: Bool { allowed && asked > 0 }
    func requestAccess() async -> Bool { asked += 1; return allowed }
    func events(from: Date, to: Date) -> [CalendarEventInfo] { stored.filter { $0.start >= from && $0.start < to } }
    func add(_ draft: EventDraft) throws -> String { added.append(draft); return "Home" }
}

private let london: Calendar = {
    var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/London")!; c.locale = Locale(identifier: "en_GB"); return c
}()
/// Monday 30 November 2026, 10:00.
private let monday = london.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 10))!
private func at(_ d: Int, _ h: Int, _ m: Int = 0, month: Int = 12) -> Date { london.date(from: DateComponents(year: 2026, month: month, day: d, hour: h, minute: m))! }

@MainActor
struct CalendarTests {
    let fake = FakeCalendar()
    var assistant: CalendarAssistant { CalendarAssistant(calendar: fake, cal: london, now: { monday }) }

    @Test func addingProposesACardAndWritesOnlyAfterTheTap() async throws {
        let a = assistant
        let reply = try #require(await a.intercept("Add lunch with Sam to my calendar tomorrow at 1pm"))
        let card = try #require(reply.context?.card)
        #expect(card.kind == .calendarEvent && card.title == "Lunch with Sam")
        #expect(card.detail.contains("13:00") && card.detail.contains("1 hour"))
        #expect(fake.added.isEmpty)                               // nothing until confirmed

        let (status, note) = await a.accept(card)
        #expect(status == .done && note?.contains("Home") == true)
        #expect(fake.added == [EventDraft(title: "Lunch with Sam", start: at(1, 13))])
    }

    @Test func vagueRequestsGetAQuestionNotAGuess() async throws {
        let reply = try #require(await assistant.intercept("Put lunch with Sam in my calendar sometime next week"))
        #expect(reply.context?.card == nil)
        #expect(reply.reply.contains("Which day and time"))
        #expect(reply.reply.contains("next week"))
    }

    @Test func durationsAreUnderstood() {
        guard case .add(let d) = assistant.parse("Schedule a dentist appointment on Friday at 9:30 for 45 minutes") else {
            Issue.record("not understood"); return
        }
        #expect(d.minutes == 45 && d.start == at(4, 9, 30))
        #expect(d.title.lowercased().contains("dentist"))
    }

    @Test func whatsOnTomorrowIsAnsweredFromTheCalendar() async throws {
        fake.stored = [CalendarEventInfo(title: "Dentist", start: at(1, 9), end: at(1, 10), isAllDay: false),
                       CalendarEventInfo(title: "Gym", start: at(1, 18), end: at(1, 19), isAllDay: false),
                       CalendarEventInfo(title: "Not tomorrow", start: at(3, 9), end: at(3, 10), isAllDay: false)]
        let reply = try #require(await assistant.intercept("What's on tomorrow?"))
        #expect(reply.reply == "Tomorrow you have:\n\u{2022} 09:00: Dentist\n\u{2022} 18:00: Gym")
        let empty = try #require(await assistant.intercept("Am I free today?"))
        #expect(empty.reply == "Today your calendar is clear.")
    }

    @Test func noPermissionMeansAPlainExplanation() async throws {
        fake.allowed = false
        let read = try #require(await assistant.intercept("What's on tomorrow?"))
        #expect(read.reply.contains("can't see your calendar"))
        let card = try #require(await assistant.intercept("Add gym to my calendar on Friday at 6pm")?.context?.card)
        let (status, note) = await assistant.accept(card)
        #expect(status == .failed && note?.contains("Calendar access is off") == true && fake.added.isEmpty)
    }

    @Test func ordinaryChatIsLeftAlone() async {
        #expect(await assistant.intercept("I had a lovely lunch today") == nil)
        #expect(await assistant.intercept("Tell me about calendars in ancient Rome") == nil)
    }
}

@MainActor
struct MessageDraftTests {
    @Test func explicitDraftsBecomeCards() throws {
        let d = try #require(MessageDrafts.explicitDraft("Text Sam saying I'm running ten minutes late"))
        #expect(d == MessageDraft(to: "Sam", body: "I'm running ten minutes late."))
        let reply = try #require(MessageDrafts().intercept("message Mum to say happy birthday!"))
        #expect(reply.context?.card?.kind == .messageDraft && reply.context?.card?.detail == "Happy birthday!")
        #expect(MessageDrafts.explicitDraft("I texted Sam yesterday") == nil)
    }

    @Test func modelWrittenDraftsGetACardAfterTheReply() async throws {
        let provider = ScriptedProvider()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let app = AppModel(db: try AppDatabase.inMemory(), models: ModelController(library: nil, practice: provider, defaults: defaults),
                           defaults: defaults, notifications: FakeNotifications(), safetyDirectory: nil, calendarStore: FakeCalendar())
        app.chat.send("Help me reply to Sam about dinner on Friday")
        try await Task.sleep(for: .milliseconds(50))
        provider.token("Here's a reply: \"Friday sounds great, see you at 7!\""); provider.finish()
        await app.chat.waitUntilIdle()
        let card = try #require(app.chat.messages.last?.context?.card)
        #expect(card.kind == .messageDraft && card.detail == "Friday sounds great, see you at 7!")
    }

    @Test func sendingIsAlwaysTheUsersTap() async throws {
        let drafts = MessageDrafts()
        let card = drafts.card(for: MessageDraft(to: "Sam", body: "Hello"))
        let pending = Task { await drafts.accept(card) }
        for _ in 0..<20 { await Task.yield() }
        #expect(drafts.composing?.body == "Hello")       // the compose sheet is showing; nothing sent
        drafts.composerFinished(sent: false)
        let (status, note) = await pending.value
        #expect(status == .dismissed && note == "Not sent")
    }
}

@MainActor
struct ShareAndIntentTests {
    private func group() -> URL {
        let u = FileManager.default.temporaryDirectory.appending(path: "group-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    @Test func sharedItemsArriveAsAChatDraft() async throws {
        let g = group()
        try ShareInbox.save(.init(kind: .text, text: "Can you come on Saturday?", sharedAt: monday), in: g)
        try ShareInbox.save(.init(kind: .url, text: "https://example.com/menu", sharedAt: monday.addingTimeInterval(1)), in: g)
        let app = AppModel(db: try AppDatabase.inMemory(), notifications: FakeNotifications(), safetyDirectory: nil,
                           widgetFolder: g, calendarStore: FakeCalendar())
        await app.collectShared()
        #expect(app.chat.pendingIsDraft)
        #expect(app.chat.pendingQuestion == "About this:\n\"Can you come on Saturday?\"\n\nAbout this link: https://example.com/menu")
        #expect(ShareInbox.takeAll(in: g).isEmpty)       // picked up exactly once
    }

    @Test func sharedScreenshotsAreReadWithOCR() async throws {
        let g = group()
        let image = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 300)).image { ctx in
            UIColor.white.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 1200, height: 300))
            ("Dinner at 7 on Friday?" as NSString).draw(at: CGPoint(x: 40, y: 100), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 64)])
        }
        try ShareInbox.save(.init(kind: .image, sharedAt: monday), imageData: image.pngData(), in: g)
        let app = AppModel(db: try AppDatabase.inMemory(), notifications: FakeNotifications(), safetyDirectory: nil,
                           widgetFolder: g, calendarStore: FakeCalendar())
        await app.collectShared()
        #expect(app.chat.pendingQuestion?.contains("Dinner at 7") == true)
    }

    @Test func howIsMiloSpeaksPlainly() throws {
        let care = CareStore(db: try AppDatabase.inMemory(), center: FakeNotifications(), widgetFolder: nil, now: { monday })
        #expect(care.statusSentence(name: "Pip") == "Pip's feeling happy and well looked after.")
    }

    @Test func extensionsShareOnlyTheInboxFolder() {
        #expect(ShareInbox.folder(in: URL(filePath: "/g"))?.path == "/g/Inbox")
        #expect(WidgetSnapshot.appGroup == "group.uk.victor.milo")
    }
}

struct DateTextTests {
    /// The detector reads relative words against the real clock; Milo's clock wins on any other day.
    @Test func relativeDaysFollowMilosClockNotTheRealOne() throws {
        let realTuesday = at(1, 9)                       // pretend the real clock says Tuesday 1 Dec
        let phrase = { (s: String, detected: Date) in
            DateText.reanchor(detected, phrase: s, now: monday, calendar: london, realNow: realTuesday)
        }
        #expect(phrase("tomorrow at 1pm", at(2, 13)) == at(1, 13))      // detector said Wed; Milo's tomorrow is Tue
        #expect(phrase("friday at 9:30", at(4, 9, 30)) == at(4, 9, 30))  // weekdays counted from Monday
        #expect(phrase("tuesday at 7pm", at(8, 19)) == at(1, 19))
        #expect(phrase("monday at 8", at(7, 8)) == at(7, 8))             // today's own weekday means next week
        #expect(phrase("at 11:30", at(1, 11, 30)) == at(30, 11, 30, month: 11))
        #expect(phrase("5 dec at 10am", at(5, 10)) == at(5, 10))         // absolute dates are left alone
        // On the real day nothing changes.
        #expect(DateText.reanchor(at(2, 13), phrase: "tomorrow", now: realTuesday, calendar: london, realNow: realTuesday) == at(2, 13))
    }
}

/// Phrasings from the user's own testing on the iPhone (backup of 01/12/2026).
@MainActor
struct RealPhrasingTests {
    let parser = ReminderParser(now: monday, calendar: london)
    func proposal(_ s: String) -> ReminderDraft? { if case .proposal(let d) = parser.parse(s) { d } else { nil } }

    @Test func everydayWaysOfAskingForAReminder() throws {
        let tenMin = try #require(proposal("add a reminder for 10min from now"))
        #expect(tenMin.date == monday.addingTimeInterval(600) && tenMin.title == "Reminder")
        #expect(proposal("Create a reminder to call mum at 6pm")?.title == "Call mum")
        #expect(proposal("Remind me in 10min")?.title == "Reminder")
        #expect(proposal("Hey Milo, remind me to call mum at 6pm")?.title == "Call mum")
        #expect(proposal("Remind me about lunch tomorrow at 1pm")?.title.lowercased().contains("lunch") == true)
        #expect(proposal("set an alarm in half an hour")?.date == monday.addingTimeInterval(1800))
        #expect(proposal("new reminder: water plants in 2 hours")?.date == monday.addingTimeInterval(7200))
    }

    @Test func greetingsStayOutOfCalendarTitles() {
        let a = CalendarAssistant(calendar: FakeCalendar(), cal: london, now: { monday })
        guard case .add(let d) = a.parse("Hi, add lunch to my calendar tomorrow 1pm") else { Issue.record("not understood"); return }
        #expect(d.title == "Lunch" && d.start == at(1, 13))
        guard case .add(let t) = a.parse("Book a table for lunch tomorrow at 1pm") else { Issue.record("not understood"); return }
        #expect(t.title.lowercased().contains("table"))
    }

    @Test func checkingTheCalendarIsUnderstood() {
        let a = CalendarAssistant(calendar: FakeCalendar(), cal: london, now: { monday })
        for s in ["check my google calendar", "check my calendar", "Can you look at my calendar?", "show me my calendar"] {
            guard case .read = a.parse(s) else { Issue.record("\(s) not read as a calendar question"); continue }
        }
    }

    @Test func theModelSeesWhatCardsActuallyDid() {
        var m = ChatMessage(id: UUID(), conversationID: UUID(), seq: 1, role: .assistant, text: "Shall I add this to your calendar?",
                            state: .complete, errorText: nil, createdAt: monday, context: nil)
        m.context = MessageContext(card: ActionCard(kind: .calendarEvent, title: "Lunch", detail: "Wed 2 Dec, 13:00 for 1 hour",
                                                    payload: "{}", primaryLabel: "Add"))
        #expect(ChatStore.historyText(m).contains("hasn't confirmed"))
        m.context?.card?.status = .done
        #expect(ChatStore.historyText(m).contains("\u{201C}Lunch\u{201D}") && ChatStore.historyText(m).contains("confirmed by the user and saved"))
    }

    @Test func searchIgnoresAskingWords() {
        #expect(AppDatabase.ftsQuery("Use my documents what is this doc?") == nil)       // nothing to search: use the document's start
        #expect(AppDatabase.ftsQuery("Use my documents, what's the address?") == "\"address\"*")
        #expect(AppDatabase.ftsQuery("the dog ate") == "\"dog\" OR \"ate\"")             // short words match exactly, not as prefixes
    }
}
