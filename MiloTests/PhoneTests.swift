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
    var calendars: [CalendarTarget] = []
    func allCalendars() -> [CalendarTarget] { calendars }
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

// MARK: - Phase 16: named calendars, follow-ups, other apps

@MainActor
final class AccountsCalendar: CalendarStoring {
    var targets: [CalendarTarget] = []
    var added: [EventDraft] = []
    var hasAccess: Bool { true }
    func requestAccess() async -> Bool { true }
    func events(from: Date, to: Date) -> [CalendarEventInfo] { [] }
    func add(_ draft: EventDraft) throws -> String { added.append(draft); return targets.first { $0.id == draft.calendarID }?.title ?? "Home" }
    func writableCalendars() -> [CalendarTarget] { targets }
}

@MainActor
struct NamedCalendarTests {
    let fake = AccountsCalendar()
    var assistant: CalendarAssistant { CalendarAssistant(calendar: fake, cal: london, now: { monday }) }
    let work = CalendarTarget(id: "w", title: "Work", account: "iCloud", isDefault: true)
    let google = CalendarTarget(id: "g", title: "victor@gmail.com", account: "Gmail")
    let holidays = CalendarTarget(id: "h", title: "Family", account: "Gmail")

    @Test func theRealPhraseGetsASensibleTitleAndTheGoogleCalendar() async throws {
        fake.targets = [work, holidays, google]
        guard case .add(let d) = assistant.parse("Book a meeting on my google calendar for Friday 1pm") else { Issue.record("not an add"); return }
        #expect(d.title == "Meeting")
        #expect(d.start == at(4, 13))
        #expect(d.calendarName == "google")
        let reply = await assistant.intercept("Book a meeting on my google calendar for Friday 1pm")
        let card = try #require(reply?.context?.card)
        #expect(card.title == "Meeting")
        #expect(card.detail.contains("victor@gmail.com"))
        _ = await assistant.accept(card)
        #expect(fake.added.first?.calendarID == "g")
    }

    @Test func titlesLoseTheRequestWords() {
        func title(_ s: String) -> String? { if case .add(let d) = assistant.parse(s) { return d.title }; return nil }
        #expect(title("Book a meeting for Friday 1 pm") == "Meeting")
        #expect(title("Book a meeting with Sam on Friday at 2pm") == "Meeting with Sam")
        #expect(title("Add lunch to my calendar tomorrow 1pm") == "Lunch")
        #expect(title("Schedule a dentist appointment on Friday at 9:30 for 45 minutes") == "Dentist appointment")
        #expect(title("Put budget review in my work calendar on Thursday at 10am") == "Budget review")
        #expect(CalendarAssistant.calendarName(in: "add lunch to my calendar tomorrow") == nil)
        #expect(CalendarAssistant.calendarName(in: "put it in my work calendar") == "work")
    }

    @Test func aCalendarThatIsNotOnThePhoneIsSaidPlainly() async {
        fake.targets = [work]
        let reply = await assistant.intercept("Book a meeting on my google calendar for Friday 1pm")
        #expect(reply?.context?.card == nil)
        #expect(reply?.reply.contains("can't see a \u{201C}Google\u{201D} calendar") == true)
        #expect(reply?.reply.contains("Work") == true)
    }

    @Test func matchingPrefersNamesThenAccounts() {
        let all = [work, holidays, google]
        #expect(CalendarAssistant.match("work", in: all) == work)
        #expect(CalendarAssistant.match("family", in: all) == holidays)
        #expect(CalendarAssistant.match("gmail", in: all) == google)
        #expect(CalendarAssistant.match("icloud", in: all) == work)
        #expect(CalendarAssistant.match("outlook", in: all) == nil)
    }

    @Test func theAnswerToWhichDayAndTimeFinishesTheEvent() async throws {
        fake.targets = [work, google]
        let a = assistant
        let asked = await a.intercept("Book a meeting for tomorrow on my Google calendar")
        #expect(asked?.reply == "What time for \u{201C}Meeting\u{201D}?")
        let reply = await a.intercept("1 pm")
        let card = try #require(reply?.context?.card)
        #expect(card.title == "Meeting")
        #expect(card.decodePayload(EventDraft.self)?.start == at(1, 13))
        #expect(card.decodePayload(EventDraft.self)?.calendarID == "g")
        // Nothing is waiting any more: the same words now mean nothing to the calendar.
        #expect(await a.intercept("1 pm") == nil)
    }

    @Test func aNewDayInTheAnswerWins() async throws {
        let a = assistant
        _ = await a.intercept("Schedule a meeting sometime")
        let reply = await a.intercept("Friday 1 pm")
        #expect(reply?.context?.card?.decodePayload(EventDraft.self)?.start == at(4, 13))
    }
}

@MainActor
struct AppLauncherTests {
    @Test func understandsOpeningApps() {
        #expect(AppLauncher.parse("Open WhatsApp") == .open(name: "WhatsApp", url: URL(string: "whatsapp://")!))
        #expect(AppLauncher.parse("hey Milo, can you open the Spotify app?") == .open(name: "Spotify", url: URL(string: "spotify://")!))
        #expect(AppLauncher.parse("take me to settings") == .open(name: "Settings", url: URL(string: UIApplication.openSettingsURLString)!))
        #expect(AppLauncher.parse("open the document about tax") == nil)
        #expect(AppLauncher.parse("open up") == nil)
    }

    @Test func understandsMessagesDirectionsAndSearches() {
        #expect(AppLauncher.parse("WhatsApp Sam saying I'm running late") == .whatsApp(text: "I'm running late.", to: "Sam"))
        #expect(AppLauncher.parse("Message Ana on WhatsApp saying see you at 8") == .whatsApp(text: "See you at 8.", to: "Ana"))
        #expect(AppLauncher.parse("Directions to King's Cross") == .directions(to: "King's Cross"))
        #expect(AppLauncher.parse("How do I get to Heathrow?") == .directions(to: "Heathrow"))
        #expect(AppLauncher.parse("Search the web for the strongest Pokémon") == .webSearch("the strongest Pokémon"))
        #expect(AppLauncher.parse("google best ramen in Soho") == .webSearch("best ramen in Soho"))
    }

    @Test func saysPlainlyThatOtherAppsMessagesCannotBeRead() async {
        #expect(AppLauncher.parse("What are my messages on WhatsApp?") == .cannotRead(app: "WhatsApp"))
        #expect(AppLauncher.parse("Read the latest message from John") == .cannotRead(app: ""))
        #expect(AppLauncher.parse("What is the message of this book?") == nil)
        #expect(AppLauncher.parse("Tell me a joke") == nil)
        let reply = await AppLauncher(open: { _ in true }).intercept("What are my messages on WhatsApp?")
        #expect(reply?.reply.contains("can't read WhatsApp messages") == true)
    }

    @Test func opensTheLinkAndReportsFailure() async {
        var opened: [URL] = []
        let ok = AppLauncher(open: { opened.append($0); return true })
        #expect(await ok.intercept("WhatsApp Sam saying on my way & nearly there")?.reply.hasPrefix("Opening WhatsApp") == true)
        #expect(opened.first?.absoluteString == "whatsapp://send?text=On%20my%20way%20%26%20nearly%20there.")
        let missing = AppLauncher(open: { _ in false })
        #expect(await missing.intercept("open Telegram")?.reply.contains("may not be installed") == true)
    }
}

@MainActor final class FakeContacts: ContactFinding {
    var people: [String: ContactInfo] = [:]
    var allowed = true
    func find(_ name: String) async -> ContactLookup {
        guard allowed else { return .noAccess }
        return people[name.lowercased()].map { .found($0) } ?? .notFound
    }
}

@MainActor
struct PhoneActionTests {
    @Test func readingOtherAppsIsRefusedHoweverItIsAsked() {
        for q in ["What's my latest WhatsApp message?", "What are my messages on WhatsApp?", "Read my last text", "Any new emails?",
                  "What did Ana say on WhatsApp?", "Check my WhatsApp", "Do I have any unread messages on Telegram?"] {
            guard case .cannotRead = AppLauncher.parse(q) else { Issue.record("not refused: \(q)"); continue }
        }
        #expect(AppLauncher.parse("What's my latest WhatsApp message?") == .cannotRead(app: "WhatsApp"))
        #expect(AppLauncher.parse("WhatsApp Sam saying check my messages") == .whatsApp(text: "Check my messages.", to: "Sam"))
    }

    @Test func understandsCallsEmailsMusicAndShortcuts() {
        #expect(AppLauncher.parse("Call Ana") == .call("Ana", video: false))
        #expect(AppLauncher.parse("FaceTime mum") == .call("mum", video: true))
        #expect(AppLauncher.parse("Email Sam about the invoice") == .email(to: "Sam", about: "the invoice"))
        #expect(AppLauncher.parse("Play Radiohead on Spotify") == .play("Radiohead", app: "spotify"))
        #expect(AppLauncher.parse("play some jazz") == .play("jazz", app: nil))
        #expect(AppLauncher.parse("Search YouTube for sourdough starter") == .searchIn(app: "youtube", query: "sourdough starter"))
        #expect(AppLauncher.parse("find coffee on maps") == .searchIn(app: "maps", query: "coffee"))
        #expect(AppLauncher.parse("Run my Morning shortcut") == .shortcut("Morning"))
        #expect(AppLauncher.parse("run the shortcut called Lights off") == .shortcut("Lights off"))
        #expect(AppLauncher.parse("Open Duolingo") == .unknownApp("Duolingo"))
        #expect(AppLauncher.parse("How much battery do I have?") == .battery)
        #expect(AppLauncher.parse("What time is it?") == .clock(date: false))
        // Ordinary chat is left alone.
        for q in ["Call me Vic", "Play a game with me", "What's the capital of Japan?", "Show me the bhaskara formula", "Open up about your feelings",
                  "Who is Merry?", "Email is hard to keep on top of"] {
            #expect(AppLauncher.parse(q) == nil, "\(q)")
        }
    }

    @Test func contactsTurnNamesIntoLinks() async {
        let contacts = FakeContacts()
        contacts.people["ana"] = ContactInfo(name: "Ana Biscio", phones: ["+44 7700 900123"], emails: ["ana@example.com"])
        var opened: [String] = []
        let apps = AppLauncher(open: { opened.append($0.absoluteString); return true }, contacts: contacts)
        #expect(await apps.intercept("Call Ana")?.reply.contains("Calling Ana Biscio") == true)
        #expect(await apps.intercept("WhatsApp Ana saying on my way")?.reply.contains("chat with Ana Biscio") == true)
        #expect(await apps.intercept("Email Ana about dinner")?.reply.contains("email to Ana Biscio") == true)
        #expect(await apps.intercept("Call Bob")?.reply.contains("can't find") == true)
        #expect(opened == ["tel://+447700900123", "whatsapp://send?phone=447700900123&text=On%20my%20way.", "mailto:ana@example.com?subject=Dinner"])
        contacts.allowed = false
        #expect(await apps.intercept("Call Ana")?.reply.contains("Settings") == true)
        #expect(PhoneNumber.international("07700 900123", region: "GB") == "447700900123")
        #expect(PhoneNumber.international("07700 900123", region: nil) == nil)
    }
}

@MainActor
struct CalendarQuestionTests {
    let fake = FakeCalendar()

    @Test func everydayWaysOfAskingAreUnderstood() {
        for q in ["do i have any meetings this week?", "any events tomorrow?", "what meetings do i have on friday", "am i free tomorrow?",
                  "what's on this week", "check out my calendar", "when is my next meeting?", "is there anything in my diary today"] {
            #expect(CalendarAssistant.isReadRequest(q), "\(q)")
        }
        for q in ["what's the capital of japan?", "do i have a favourite food?", "who is merry?", "any ideas for dinner?"] {
            #expect(!CalendarAssistant.isReadRequest(q), "\(q)")
        }
    }

    @Test func followUpsAndTheNamedCalendar() async {
        fake.stored = [CalendarEventInfo(title: "Dentist", start: at(1, 13), end: at(1, 14), isAllDay: false, calendarID: "g", calendar: "victor@gmail.com"),
                       CalendarEventInfo(title: "Gym", start: at(1, 18), end: at(1, 19), isAllDay: false, calendarID: "h", calendar: "Home")]
        fake.calendars = [CalendarTarget(id: "h", title: "Home", account: "iCloud", isDefault: true), CalendarTarget(id: "g", title: "victor@gmail.com", account: "Gmail")]
        let a = CalendarAssistant(calendar: fake, cal: london, now: { monday })
        #expect(await a.intercept("Check out my calendar")?.reply.contains("Today your calendar is clear. I looked at 2 calendars") == true)
        let tomorrow = await a.intercept("And tomorrow?")?.reply ?? ""
        #expect(tomorrow.contains("13:00: Dentist (victor@gmail.com)") && tomorrow.contains("18:00: Gym (Home)"))
        #expect(await a.intercept("Are you sure?")?.reply.hasPrefix("Yes. Tomorrow you have") == true)
        let google = await a.intercept("What's on my Google calendar tomorrow?")?.reply ?? ""
        #expect(google.contains("Dentist") && !google.contains("Gym"))
        #expect(await a.intercept("When is my next meeting?")?.reply.contains("\u{201C}Dentist\u{201D}, Tuesday 1 December at 13:00") == true)
        #expect(await a.intercept("And tomorrow?") != nil)
        #expect(await CalendarAssistant(calendar: fake, cal: london, now: { monday }).intercept("And tomorrow?") == nil)   // nothing to follow
    }
}

struct MarkdownTests {
    @Test func blocksAreToldApart() {
        let text = "# Title\nSome **bold** text\nsecond line\n\n- one\n  - nested\n1. first\n2) second\n> quoted\n> more\n\n---\n```swift\nlet a = 1\n```\n| A | B |\n|---|---|\n| 1 | 2 |"
        #expect(MarkdownBlock.parse(text) == [
            .heading(level: 1, "Title"), .paragraph("Some **bold** text\nsecond line"), .bullet(indent: 0, "one"), .bullet(indent: 1, "nested"),
            .numbered(indent: 0, marker: "1.", "first"), .numbered(indent: 0, marker: "2.", "second"), .quote("quoted\nmore"), .rule,
            .code(language: "swift", "let a = 1"), .table(header: ["A", "B"], rows: [["1", "2"]]),
        ])
    }

    @Test func aReplyStillBeingWrittenShowsWhatItHas() {
        #expect(MarkdownBlock.parse("Here:\n```python\nprint(1)") == [.paragraph("Here:"), .code(language: "python", "print(1)")])
        #expect(String(MarkdownInline.attributed("an **unfinished bold").characters) == "an **unfinished bold")
        #expect(String(MarkdownInline.attributed("*The Lord of the Rings* is `long`").characters) == "The Lord of the Rings is long")
    }

    @Test func mathsBecomesPlainSymbols() {
        #expect(MarkdownInline.maths(#"the area $A$ is equal to $\pi r^2$"#) == "the area A is equal to π r²")
        #expect(MarkdownInline.maths("It costs $5 and $10") == "It costs $5 and $10")
        #expect(MarkdownInline.maths(#"$x = \frac{-b \pm \sqrt{\Delta}}{2a}$"#) == "x = (-b ± √(Δ))/(2a)")
    }
}
