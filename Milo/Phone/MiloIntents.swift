import AppIntents
import Foundation

/// Siri and Shortcuts. Everything runs on the phone; anything with side effects asks first.

struct AskMiloIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Milo"
    static let description = IntentDescription("Opens Milo and asks your question.")
    /// The model needs the GPU, which iOS doesn't allow in the background, so this opens the app.
    static let openAppWhenRun = true

    @Parameter(title: "Question") var question: String

    @MainActor func perform() async throws -> some IntentResult {
        AppModel.shared.chat.pendingQuestion = question
        return .result()
    }
}

/// For the Action Button, Siri and Shortcuts: opens Milo already listening.
struct TalkToMiloIntent: AppIntent {
    static let title: LocalizedStringResource = "Talk to Milo"
    static let description = IntentDescription("Opens Milo listening, so you can just start speaking.")
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        AppModel.shared.talkRequested = true
        return .result()
    }
}

struct RememberIntent: AppIntent {
    static let title: LocalizedStringResource = "Tell Milo to remember"
    static let description = IntentDescription("Adds a memory. You can review it in Settings \u{2192} Memories.")

    @Parameter(title: "What to remember") var fact: String

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let reply = AppModel.shared.memory.intercept("remember that \(fact)")
        return .result(dialog: IntentDialog(stringLiteral: reply?.reply ?? "I couldn't save that."))
    }
}

struct AddReminderIntent: AppIntent {
    static let title: LocalizedStringResource = "Add a reminder with Milo"
    static let description = IntentDescription("Creates a reminder notification after you confirm it.")

    @Parameter(title: "Reminder") var title: String
    @Parameter(title: "When") var date: Date

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let draft = ReminderDraft(title: title, date: date)
        if let problem = ToolRequestValidator.validate(draft).first {
            return .result(dialog: IntentDialog(stringLiteral: problem.errorDescription ?? "That reminder doesn't look right."))
        }
        let when = ReminderFormat.describe(date, recurrence: .none)
        try await requestConfirmation(dialog: IntentDialog(stringLiteral: "Remind you to \(title.lowercasedFirst) \(when)?"))
        let card = ActionCard(kind: .reminder, title: title, detail: when, payload: ActionCard.payload(draft), primaryLabel: "Set")
        let (status, note) = await AppModel.shared.reminders.accept(card)
        return .result(dialog: IntentDialog(stringLiteral: status == .done ? "Done. \(note ?? "")" : (note ?? "I couldn't set that.")))
    }
}

struct HowIsMiloIntent: AppIntent {
    static let title: LocalizedStringResource = "How is Milo?"
    static let description = IntentDescription("Say hello to Milo.")

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: IntentDialog(stringLiteral: "\(AppModel.shared.profile.profile.name) is here. Ready when you are."))
    }
}

struct MiloShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: TalkToMiloIntent(), phrases: ["Talk to \(.applicationName)", "Open \(.applicationName)", "Hey \(.applicationName)"],
                    shortTitle: "Talk to Milo", systemImageName: "waveform")
        AppShortcut(intent: AskMiloIntent(), phrases: ["Ask \(.applicationName)"],
                    shortTitle: "Ask Milo", systemImageName: "bubble.left")
        AppShortcut(intent: RememberIntent(), phrases: ["Tell \(.applicationName) to remember", "\(.applicationName) remember this"],
                    shortTitle: "Remember", systemImageName: "brain")
        AppShortcut(intent: AddReminderIntent(), phrases: ["Add a reminder with \(.applicationName)"],
                    shortTitle: "Add reminder", systemImageName: "bell")
        AppShortcut(intent: HowIsMiloIntent(), phrases: ["How is \(.applicationName)", "How's \(.applicationName) doing"],
                    shortTitle: "How's Milo", systemImageName: "face.smiling")
    }
}
