import AVFoundation
import EventKit
import Speech
import SwiftUI
import UserNotifications

/// Every permission Milo might use, what it's for, and its current state.
struct PermissionsView: View {
    @State private var notifications = "Checking…"
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            Section {
                row("Notifications", "bell", notifications, "Reminders, and the occasional nudge when Milo needs you.")
                row("Calendars", "calendar", calendarStatus, "Adding events you confirm, and answering \u{201C}what's on tomorrow?\u{201D}.")
                row("Microphone", "mic", micStatus, "Only while you hold the talk button. Nothing is recorded.")
                row("Speech recognition", "waveform", speechStatus, "Turning your voice into text, on this iPhone only.")
            } footer: {
                Text("Milo asks for each one the first time you use the feature that needs it. Saying no only turns off that feature.")
            }
            Section {
                Button("Open iPhone Settings for Milo", systemImage: "gear") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
            Section("Never used") {
                Text("Contacts, location, photos library, camera, health, tracking and network access. Milo picks recipients in the Messages sheet, and you choose any files or photos yourself.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Permissions")
        .task {
            let s = await UNUserNotificationCenter.current().notificationSettings()
            notifications = switch s.authorizationStatus {
            case .authorized, .provisional, .ephemeral: "Allowed"
            case .denied: "Off"
            default: "Not asked yet"
            }
        }
    }

    private var calendarStatus: String {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: "Allowed"
        case .writeOnly: "Add only"
        case .denied, .restricted: "Off"
        default: "Not asked yet"
        }
    }
    private var micStatus: String {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: "Allowed"
        case .denied: "Off"
        default: "Not asked yet"
        }
    }
    private var speechStatus: String {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: "Allowed"
        case .denied, .restricted: "Off"
        default: "Not asked yet"
        }
    }

    private func row(_ title: String, _ symbol: String, _ status: String, _ why: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label(title, systemImage: symbol)
                Spacer()
                Text(status).foregroundStyle(status == "Allowed" ? .green : .secondary)
            }
            Text(why).font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
