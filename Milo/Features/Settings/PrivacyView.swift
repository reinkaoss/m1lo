import SwiftUI

struct PrivacyView: View {
    var body: some View {
        List {
            Section {
                Text("Milo has no account, no server and no analytics. The app contains no code that connects to the internet, and it's checked for that on every build.")
            }
            Section("What stays on this iPhone") {
                point("Conversations, memories, reminders and documents", "Stored in Milo's own private storage, protected by iOS Data Protection (encrypted while the phone is locked after a restart).")
                point("The model", "Runs on the phone's own chip. You copy it in yourself; Milo never downloads anything.")
                point("Your voice", "Turned into text on this iPhone with on-device recognition only. No audio is recorded or saved.")
                point("Documents and photos you add", "Read on this iPhone, including text recognition for scans and photos.")
            }
            Section("When something leaves the app") {
                point("Backups you export", "Only where you save them. They're encrypted with your passphrase unless you choose otherwise. Models aren't included.")
                point("Calendar events and reminders", "Added only after you tap to confirm. If that calendar syncs with iCloud or Google, iOS syncs it, not Milo.")
                point("Messages Milo drafts", "Open in the Messages app or share sheet for you to send. Milo never sends anything itself.")
            }
            Section("Your control") {
                point("See and edit what Milo remembers", "Settings \u{2192} Memories.")
                point("Delete everything", "Settings \u{2192} Delete all Milo data.")
            }
        }
        .navigationTitle("Privacy")
    }

    private func point(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            Text(detail).font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}
