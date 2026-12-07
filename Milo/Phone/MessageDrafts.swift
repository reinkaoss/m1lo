import Foundation
import MessageUI
import Observation
import SwiftUI

struct MessageDraft: Codable, Equatable, Sendable, Identifiable {
    var to: String?
    var body: String
    /// The recipient's number, found in Contacts when the draft is opened.
    var number: String?
    var id: String { body }
}

/// Drafts messages for the user to send themselves. Milo never sends anything.
@MainActor @Observable
final class MessageDrafts {
    /// The draft being shown in the compose sheet, if any.
    var composing: MessageDraft?
    /// Looks the recipient up so Messages opens already addressed.
    var contacts: (any ContactFinding)?
    private var finish: CheckedContinuation<ActionCard.Status, Never>?

    /// "Text Sam saying I'm running late" → recipient Sam, body "I'm running late".
    static func explicitDraft(_ text: String) -> MessageDraft? {
        let patterns = [
            #"(?i)^(?:please\s+)?(?:can you\s+)?(?:text|message|send a message to|write a message to|draft a message to|draft a text to)\s+(.+?)\s+(?:saying|to say|that says|that)\s+(.+)$"#,
        ]
        for p in patterns {
            guard let re = try? NSRegularExpression(pattern: p), let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let r1 = Range(m.range(at: 1), in: text), let r2 = Range(m.range(at: 2), in: text) else { continue }
            var body = String(text[r2]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { return nil }
            body = body.capitalisedFirst
            if let last = body.last, !".!?".contains(last) { body += "." }
            return MessageDraft(to: String(text[r1]), body: body)
        }
        return nil
    }

    /// "Help me reply to Sam about dinner": the model writes the reply, then a card offers to send it.
    static func wantsModelDraft(_ text: String) -> Bool {
        text.lowercased().range(of: #"\b(help me (reply|respond|write)|draft (a )?(reply|message|text)|write (a )?(reply|message|text)|what should i (say|reply|text))\b"#,
                                options: .regularExpression) != nil
    }

    func intercept(_ text: String) -> Interception? {
        guard let draft = Self.explicitDraft(text) else { return nil }
        return Interception(reply: "Here's a draft. You'll choose who it goes to and send it yourself.", context: MessageContext(card: card(for: draft)))
    }

    func card(for draft: MessageDraft) -> ActionCard {
        ActionCard(kind: .messageDraft, title: draft.to.map { "Message to \($0)" } ?? "Message", detail: draft.body,
                   payload: ActionCard.payload(draft), primaryLabel: "Open in Messages")
    }

    /// Strips quotes or a leading "Here's a reply:" the model may add.
    static func cleaned(_ reply: String) -> String {
        var t = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        t = t.replacingOccurrences(of: #"(?i)^(here'?s|here is)( a| your)? (draft|reply|message|text)[^:\n]*:\s*"#, with: "", options: .regularExpression)
        if t.count > 1, let f = t.first, let l = t.last, ("\"\u{201C}".contains(f) && "\"\u{201D}".contains(l)) { t = String(t.dropFirst().dropLast()) }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Opens the compose sheet and waits for the user to send or cancel.
    func accept(_ card: ActionCard) async -> (ActionCard.Status, String?) {
        guard var draft = card.decodePayload(MessageDraft.self) else { return (.failed, "That draft couldn't be read.") }
        if let to = draft.to, case .found(let c)? = await contacts?.find(to), let phone = c.phones.first { draft.number = PhoneNumber.dialable(phone) }
        let status = await withCheckedContinuation { c in
            finish = c
            composing = draft
        }
        return (status, status == .done ? "Handed to Messages" : "Not sent")
    }

    func composerFinished(sent: Bool) {
        composing = nil
        finish?.resume(returning: sent ? .done : .dismissed)
        finish = nil
    }

    static var canSendText: Bool { MFMessageComposeViewController.canSendText() }
}

/// Messages' compose sheet, or the share sheet where Messages isn't available (e.g. the simulator).
struct ComposeSheet: UIViewControllerRepresentable {
    let draft: MessageDraft
    let done: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(done: done) }

    func makeUIViewController(context: Context) -> UIViewController {
        if MessageDrafts.canSendText {
            let vc = MFMessageComposeViewController()
            vc.body = draft.body
            if let number = draft.number { vc.recipients = [number] }
            vc.messageComposeDelegate = context.coordinator
            return vc
        }
        let vc = UIActivityViewController(activityItems: [draft.body], applicationActivities: nil)
        vc.completionWithItemsHandler = { _, completed, _, _ in context.coordinator.done(completed) }
        return vc
    }

    func updateUIViewController(_ vc: UIViewController, context: Context) {}

    final class Coordinator: NSObject, MFMessageComposeViewControllerDelegate {
        let done: (Bool) -> Void
        init(done: @escaping (Bool) -> Void) { self.done = done }
        func messageComposeViewController(_ controller: MFMessageComposeViewController, didFinishWith result: MessageComposeResult) {
            done(result == .sent)
        }
    }
}
