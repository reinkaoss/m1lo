import CharacterEngine
import SwiftUI

struct HomeView: View {
    let store: ProfileStore
    var expiryDays: Int? = nil
    @State private var customising = false
    @State private var reactionText: String? = "Oh, hello you."

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                if let days = expiryDays, days <= 2 {
                    Banner(text: days <= 0 ? "Milo's install expires today. Refresh it in SideStore now, or it won't open."
                                           : "Milo's install expires in \(days) day\(days == 1 ? "" : "s"). Refresh it in SideStore soon.",
                           systemImage: "clock.badge.exclamationmark", tint: .orange)
                }
                if let problem = store.problem {
                    Banner(text: problem, systemImage: "exclamationmark.triangle.fill", tint: .orange)
                }
                #if DEBUG
                if !store.catalog.issues.isEmpty {
                    Banner(text: "Asset manifest issues:\n" + store.catalog.issues.joined(separator: "\n"),
                           systemImage: "ladybug.fill", tint: .red)
                }
                #endif
                CharacterView(appearance: store.profile.appearance, expression: .idle, onReaction: { reaction in
                    reactionText = reaction.phrase
                })
                    .aspectRatio(1, contentMode: .fit)
                    .overlay(alignment: .top) {
                        GeometryReader { geometry in
                            if let reactionText {
                                CharacterSpeechBubble(reactionText)
                                    .frame(maxWidth: .infinity)
                                    .padding(.top, geometry.size.height * 0.13)
                            }
                        }
                        .allowsHitTesting(false)
                    }
                Text(store.profile.name).font(.largeTitle.bold()).foregroundStyle(.white)
                Text("A little company. Always here.").font(.subheadline).foregroundStyle(.secondary)
                Button("Customise", systemImage: "paintpalette") { customising = true }
                    .buttonStyle(.borderedProminent)

            }
            .padding()
        }
        .background(Color(red: 0.11, green: 0.12, blue: 0.17).ignoresSafeArea())
        .fullScreenCover(isPresented: $customising) { CreatorView(store: store) }
        .onAppear { if reactionText == nil { reactionText = "There you are." } }
        .onChange(of: store.profile.appearance) { _, _ in reactionText = "Now that’s a look." }
        .task(id: reactionText) {
            guard reactionText != nil else { return }
            do { try await Task.sleep(for: .seconds(5)); reactionText = nil } catch {}
        }
    }
}

private struct Banner: View {
    let text: String, systemImage: String, tint: Color
    var body: some View {
        Label(text, systemImage: systemImage)
            .font(.footnote)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(tint.opacity(0.2), in: .rect(cornerRadius: 12))
            .foregroundStyle(.white)
    }
}
