import CharacterEngine
import SwiftUI

/// Hands-free conversation with Milo. Everything said is also saved in the chat.
struct TalkView: View {
    let app: AppModel
    @Environment(\.dismiss) private var dismiss

    private var talk: TalkController { app.talk }

    private var expression: CharacterExpression {
        switch talk.state {
        case .off: .idle
        case .listening: .focused
        case .thinking: .thinking
        case .speaking: .talking
        }
    }

    private var status: String {
        switch talk.state {
        case .off: "Paused. Tap to talk."
        case .listening: talk.heard.isEmpty ? (talk.awaitingAnswer ? "Say yes or no" : "Listening\u{2026}") : "Listening\u{2026} pause when you\u{2019}re done"
        case .thinking: talk.heard.isEmpty && talk.reply.isEmpty ? "Getting ready\u{2026}" : "Thinking\u{2026}"
        case .speaking: "Speaking\u{2026} tap to interrupt"
        }
    }

    private var text: String {
        switch talk.state {
        case .listening, .off: talk.heard
        case .thinking, .speaking: talk.reply
        }
    }

    var body: some View {
        VStack(spacing: 20) {
            HStack {
                Spacer()
                Button("End", systemImage: "xmark") { talk.stop(); dismiss() }
                    .labelStyle(.iconOnly)
                    .font(.title2)
                    .buttonStyle(.bordered)
                    .clipShape(Circle())
                    .accessibilityLabel("End talk mode")
            }
            Spacer(minLength: 0)
            CharacterView(appearance: app.profile.profile.appearance, expression: expression, fill: 1)
                .frame(width: 200, height: 200)
            Text(status)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
                .contentTransition(.opacity)
                .animation(.default, value: talk.state)
            ScrollView {
                Text(text)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }
            .frame(maxHeight: 180)
            .defaultScrollAnchor(.bottom)
            Spacer(minLength: 0)
            Button(action: talk.tap) {
                Image(systemName: buttonIcon)
                    .font(.system(size: 34, weight: .semibold))
                    .frame(width: 92, height: 92)
                    .background(Circle().fill(talk.state == .listening ? Color.accentColor : Color.white.opacity(0.15)))
                    .foregroundStyle(.white)
            }
            .accessibilityLabel(buttonLabel)
            Text("Speech is recognised on this iPhone and never recorded.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding()
        .background(Color(red: 0.11, green: 0.12, blue: 0.17).ignoresSafeArea())
        .task { await talk.start() }
        .onDisappear { talk.stop() }
        .alert("Talk", isPresented: Binding(get: { talk.problem != nil }, set: { if !$0 { talk.problem = nil } })) {
            Button("OK") {}
        } message: { Text(talk.problem ?? "") }
        .sensoryFeedback(.impact(weight: .light), trigger: talk.state)
    }

    private var buttonIcon: String {
        switch talk.state {
        case .off: "mic.fill"
        case .listening: "waveform"
        case .thinking, .speaking: "hand.raised.fill"
        }
    }

    private var buttonLabel: String {
        switch talk.state {
        case .off: "Start talking"
        case .listening: "Send now"
        case .thinking, .speaking: "Interrupt Milo"
        }
    }
}
