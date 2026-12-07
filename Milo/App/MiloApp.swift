import SwiftUI
import UIKit

@main
struct MiloApp: App {
    @State private var app = AppModel.shared

    init() { NotificationPresenter.shared.install() }   // before launch finishes, so no notification is missed
    var body: some Scene { WindowGroup { RootView(app: app) } }
}

struct RootView: View {
    let app: AppModel
    @State private var tab = Tab.home
    @Environment(\.scenePhase) private var scenePhase

    enum Tab: Hashable { case home, chat, settings }

    var body: some View {
        TabView(selection: $tab) {
            SwiftUI.Tab("Milo", systemImage: "face.smiling", value: Tab.home) {
                HomeView(store: app.profile, expiryDays: app.reminders.daysUntilExpiry)
            }
            SwiftUI.Tab("Chat", systemImage: "bubble.left.and.bubble.right", value: Tab.chat) {
                ChatView(app: app)
            }
            SwiftUI.Tab("Settings", systemImage: "gearshape", value: Tab.settings) { SettingsView(app: app) }
        }
        .task { await app.didLaunch() }
        .onOpenURL { url in   // from the widget: straight into talk mode
            guard url.scheme == "milo" else { return }
            if url.host == "talk" { tab = .chat; app.talkRequested = true } else { tab = .home }
        }
        .onChange(of: app.talkRequested) { _, wanted in if wanted { tab = .chat } }
        .onChange(of: app.chat.pendingQuestion) { _, q in if q != nil { tab = .chat } }
        .sheet(item: Binding(get: { app.drafts.composing }, set: { if $0 == nil { app.drafts.composerFinished(sent: false) } })) { draft in
            ComposeSheet(draft: draft) { sent in app.drafts.composerFinished(sent: sent) }.ignoresSafeArea()
        }
        .onChange(of: app.profile.profile) { _, _ in app.refreshWidget() }
        .onChange(of: app.profile.profile.name) { _, name in app.chat.personaName = name }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { app.didEnterBackground() }
            if phase == .active { Task { await app.didBecomeActive() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            app.didReceiveMemoryWarning()
        }
    }
}
