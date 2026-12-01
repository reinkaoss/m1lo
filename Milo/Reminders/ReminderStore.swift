import AIEngine
import Foundation
import GRDB
import Observation

extension AppDatabase {
    func reminders() throws -> [Reminder] {
        try writer.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM reminder ORDER BY anchor").map { row in
                Reminder(id: UUID(uuidString: row["id"]) ?? UUID(), title: row["title"], notes: row["notes"],
                         anchor: Date(timeIntervalSinceReferenceDate: row["anchor"]),
                         recurrence: Recurrence(rawValue: row["recurrence"]) ?? .none, completed: row["completed"],
                         createdAt: Date(timeIntervalSinceReferenceDate: row["createdAt"]))
            }
        }
    }
    func saveReminder(_ r: Reminder) throws {
        try writer.write { db in
            try db.execute(sql: """
                INSERT INTO reminder (id, title, notes, anchor, recurrence, completed, createdAt) VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET title = excluded.title, notes = excluded.notes, anchor = excluded.anchor,
                    recurrence = excluded.recurrence, completed = excluded.completed
                """, arguments: [r.id.uuidString, r.title, r.notes, r.anchor.timeIntervalSinceReferenceDate,
                                 r.recurrence.rawValue, r.completed, r.createdAt.timeIntervalSinceReferenceDate])
        }
    }
    func deleteReminder(_ id: UUID) throws {
        try writer.write { db in try db.execute(sql: "DELETE FROM reminder WHERE id = ?", arguments: [id.uuidString]) }
    }
}

/// Reminders: chat proposals, confirmation, storage and notifications.
@MainActor @Observable
final class ReminderStore {
    private(set) var reminders: [Reminder] = []
    var problem: String?
    /// When the free-signed install stops opening (nil if unknown, e.g. in the simulator).
    let signingExpiry: Date?

    private let db: AppDatabase?
    private let scheduler: ReminderScheduler
    private let provider: any LocalModelProvider
    private let now: () -> Date
    var calendar: Calendar { scheduler.calendar }

    init(db: AppDatabase?, provider: any LocalModelProvider, center: any NotificationScheduling = SystemNotificationScheduler(),
         calendar: Calendar = .current, signingExpiry: Date? = SigningInfo.expiry(), now: @escaping () -> Date = { .now }) {
        self.db = db
        self.provider = provider
        self.scheduler = ReminderScheduler(center: center, calendar: calendar)
        self.signingExpiry = signingExpiry
        self.now = now
        reload()
    }

    func reload() {
        do { reminders = try db?.reminders() ?? [] } catch { problem = error.localizedDescription }
    }

    var upcoming: [Reminder] {
        let t = now()
        return reminders.filter { !$0.completed && $0.nextFire(after: t, calendar: calendar) != nil }
            .sorted { ($0.nextFire(after: t, calendar: calendar) ?? .distantFuture) < ($1.nextFire(after: t, calendar: calendar) ?? .distantFuture) }
    }
    var overdue: [Reminder] { reminders.filter { $0.isOverdue(now: now()) } }
    var completed: [Reminder] { reminders.filter(\.completed) }

    // MARK: Chat

    func intercept(_ text: String) async -> Interception? {
        let parser = ReminderParser(now: now(), calendar: calendar)
        switch parser.parse(text) {
        case .none:
            return nil
        case .needsDate(let title):
            if let draft = await askModel(text), ToolRequestValidator.validate(draft, now: now()).isEmpty {
                return proposal(draft, intro: "Here's what I understood:")
            }
            return Interception(reply: title.isEmpty
                ? "What should I remind you about, and when? For example: \u{201C}remind me to call Mum tomorrow at 6pm\u{201D}."
                : "When should I remind you to \(title.lowercasedFirst)? Tell me a day and time, like \u{201C}tomorrow at 9am\u{201D}.")
        case .needsTime(let draft, let vague):
            return proposal(draft, intro: "You said \u{201C}\(vague)\u{201D}, so I've picked a time. Change it in Reminders if it's wrong.")
        case .inPast(let draft):
            return Interception(reply: "\(ReminderFormat.describe(draft.date, recurrence: .none, calendar: calendar, now: now()).capitalisedFirst) has already passed. When should it be instead?")
        case .proposal(let draft):
            let problems = ToolRequestValidator.validate(draft, now: now())
            guard problems.isEmpty else { return Interception(reply: problems[0].errorDescription ?? "That doesn't look right.") }
            return proposal(draft, intro: "Shall I set this?")
        }
    }

    private func proposal(_ d: ReminderDraft, intro: String) -> Interception {
        let when = ReminderFormat.describe(d.date, recurrence: d.recurrence, calendar: calendar, now: now())
        let card = ActionCard(kind: .reminder, title: d.title, detail: when.capitalisedFirst,
                              payload: ActionCard.payload(d), primaryLabel: "Set reminder")
        return Interception(reply: intro, context: MessageContext(card: card))
    }

    /// Fallback for phrasing the parser can't date: ask the model for strict JSON, then validate it.
    private func askModel(_ text: String) async -> ReminderDraft? {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.calendar = calendar; f.timeZone = calendar.timeZone
        f.dateFormat = "yyyy-MM-dd'T'HH:mm (EEEE)"
        let system = """
            Turn the user's reminder request into JSON only: {"title": "...", "datetime": "YYYY-MM-DDTHH:MM", "recurrence": "none"}.
            recurrence is one of none, daily, weekdays, weekly, monthly. The current local time is \(f.string(from: now())).
            If no time is given, reply {"title": "...", "datetime": ""}.
            """
        var out = ""
        do {
            for try await e in provider.generate(prompt: PromptPackage(system: system, messages: [.init(role: .user, text: text)]),
                                                 options: GenerationOptions(maxTokens: 80, temperature: 0)) {
                if case .token(let t) = e { out += t }
            }
        } catch { return nil }
        return ToolRequestValidator.parseModelProposal(out, calendar: calendar)
    }

    /// The user tapped "Set reminder".
    func accept(_ card: ActionCard) async -> (ActionCard.Status, String?) {
        guard let draft = card.decodePayload(ReminderDraft.self) else { return (.failed, "That reminder couldn't be read.") }
        if let problem = ToolRequestValidator.validate(draft, now: now()).first { return (.failed, problem.errorDescription) }
        guard await scheduler.center.requestAuthorization() else {
            return (.failed, "Notifications are off for Milo. Turn them on in the iPhone's Settings \u{2192} Notifications \u{2192} Milo, then try again.")
        }
        add(draft)
        return (.done, "Set for \(ReminderFormat.describe(draft.date, recurrence: draft.recurrence, calendar: calendar, now: now()))")
    }

    // MARK: Editing

    @discardableResult
    func add(_ d: ReminderDraft) -> Reminder? {
        guard let db else { return nil }
        let r = Reminder(id: UUID(), title: d.title, notes: d.notes, anchor: d.date, recurrence: d.recurrence, completed: false, createdAt: now())
        do { try db.saveReminder(r) } catch { problem = error.localizedDescription; return nil }
        changed()
        return r
    }

    func update(_ r: Reminder) {
        do { try db?.saveReminder(r) } catch { problem = error.localizedDescription }
        changed()
    }

    func setCompleted(_ r: Reminder, _ done: Bool) { var r = r; r.completed = done; update(r) }

    func delete(_ r: Reminder) {
        do { try db?.deleteReminder(r.id) } catch { problem = error.localizedDescription }
        changed()
    }

    private func changed() {
        reload()
        enqueueReschedule()
    }

    /// Run at launch and after every change: puts every pending notification back exactly as the database says.
    /// Calls run one after another, so two quick edits can't interleave and wipe each other's notifications.
    func rescheduleAll() async { await enqueueReschedule().value }

    /// Joins the queue straight away (not from inside a later task), so the order of changes is the order of runs.
    @discardableResult
    private func enqueueReschedule() -> Task<Void, Never> {
        let previous = rescheduling
        let task = Task {
            await previous?.value
            await scheduler.reschedule(reminders, now: now())   // reads the latest reminders when it actually runs
            await scheduleExpiryWarning()
        }
        rescheduling = task
        return task
    }
    private var rescheduling: Task<Void, Never>?

    // MARK: Signing expiry

    var daysUntilExpiry: Int? {
        guard let signingExpiry else { return nil }
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: now()), to: calendar.startOfDay(for: signingExpiry)).day
    }

    /// A notification the day before the install expires, at 10:00.
    private func scheduleExpiryWarning() async {
        let id = "milo.expiry"
        await scheduler.center.removePending(ids: [id])
        guard let expiry = signingExpiry, let dayBefore = calendar.date(byAdding: .day, value: -1, to: expiry),
              let at = calendar.date(bySettingHour: 10, minute: 0, second: 0, of: dayBefore), at > now() else { return }
        try? await scheduler.center.add(id: id, title: "Refresh Milo today",
                                        body: "Milo's install expires tomorrow. Refresh it in SideStore so it keeps opening (and your reminders keep working).",
                                        components: calendar.dateComponents([.year, .month, .day, .hour, .minute], from: at), repeats: false)
    }
}

/// Reads when a sideloaded, free-signed install expires, from its embedded provisioning profile.
enum SigningInfo {
    static func expiry(bundle: Bundle = .main) -> Date? {
        guard let url = bundle.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return nil }
        return expiry(fromProfile: data)
    }

    /// The profile is a signed container with an XML plist inside; read the plist part.
    static func expiry(fromProfile data: Data) -> Date? {
        guard let start = data.range(of: Data("<?xml".utf8)), let end = data.range(of: Data("</plist>".utf8)),
              start.lowerBound < end.upperBound,
              let plist = try? PropertyListSerialization.propertyList(from: data[start.lowerBound..<end.upperBound], format: nil) as? [String: Any]
        else { return nil }
        return plist["ExpirationDate"] as? Date
    }
}

extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
    var capitalisedFirst: String { prefix(1).uppercased() + dropFirst() }
}
