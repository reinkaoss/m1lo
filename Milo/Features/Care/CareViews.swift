import CharacterEngine
import SwiftUI

/// Needs and activities under Milo on Home.
struct CarePanel: View {
    let care: CareStore
    var appearance: CharacterAppearance = .default
    @State private var playing: Game?
    @State private var note: String?

    enum Game: String, Identifiable { case snacks, peekaboo; var id: String { rawValue } }

    var body: some View {
        let s = care.current
        VStack(spacing: 14) {
            HStack {
                Text(care.mood.label).font(.headline)
                Spacer()
                if s.isAsleep { Label("Asleep", systemImage: "moon.zzz.fill").font(.caption).foregroundStyle(.secondary) }
            }
            ForEach(Needs.Kind.allCases, id: \.self) { k in
                HStack(spacing: 10) {
                    Image(systemName: k.symbol).frame(width: 22).foregroundStyle(color(s.needs[k]))
                    ProgressView(value: s.needs[k], total: 100).tint(color(s.needs[k]))
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(k.label)
                .accessibilityValue("\(Int(s.needs[k])) percent")
            }
            HStack(spacing: 8) {
                ForEach([CareActivity.feed, .play, .bathe, .sleep], id: \.self) { a in
                    Button { tap(a) } label: {
                        VStack(spacing: 4) {
                            Image(systemName: a == .sleep && s.isAsleep ? "sun.max.fill" : a.symbol).font(.title3)
                            Text(a == .sleep && s.isAsleep ? "Wake" : a.label).font(.caption)
                        }
                        .frame(maxWidth: .infinity, minHeight: 54)
                    }
                    .buttonStyle(.bordered)
                }
            }
            if let note { Text(note).font(.footnote).foregroundStyle(.secondary).transition(.opacity) }
        }
        .padding()
        .background(Color.white.opacity(0.06), in: .rect(cornerRadius: 16))
        .sheet(item: $playing) { game in
            switch game {
            case .snacks: SnackCatchView(appearance: appearance) { r in care.reward(happiness: r.happiness, hunger: r.hunger) }
            case .peekaboo: PeekabooView(appearance: appearance) { r in care.reward(happiness: r) }
            }
        }
    }

    private func color(_ v: Double) -> Color { v < 25 ? .red : (v < 50 ? .orange : .green) }

    private func tap(_ a: CareActivity) {
        if a == .play {
            if care.current.isAsleep { say("Shh, Milo's asleep. Wake them first."); return }
            let wait = care.current.remainingCooldown(.play, now: .now)
            if wait > 0 { say("Milo needs a breather. Play again in \(Int(wait / 60) + 1) min."); return }
            playing = Bool.random() ? .snacks : .peekaboo
            return
        }
        switch care.perform(a) {
        case .done: say(a == .feed ? "Nom nom." : a == .bathe ? "Squeaky clean." : "Milo loves that.")
        case .tooSoon(let t): say("Not yet. Try again in \(Int(t / 60) + 1) min.")
        case .asleep: say("Shh, Milo's asleep.")
        case .wentToSleep: say("Night night.")
        case .wokeUp: say("Milo's awake.")
        }
    }

    private func say(_ text: String) {
        withAnimation { note = text }
        Task { try? await Task.sleep(for: .seconds(3)); withAnimation { if note == text { note = nil } } }
    }
}

// MARK: - Snack Catch

struct SnackCatchView: View {
    var appearance: CharacterAppearance = .default
    let finished: ((happiness: Double, hunger: Double)) -> Void
    @State private var game = SnackCatchGame()
    @State private var last: Date?
    @State private var done = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                TimelineView(.animation(paused: done)) { ctx in
                    ZStack {
                        ForEach(game.items) { item in
                            Image(systemName: item.symbol).font(.system(size: 32))
                                .foregroundStyle(item.isSock ? Color.gray : snackColour(item.symbol))
                                .position(x: item.x * geo.size.width, y: item.y * (geo.size.height - 90))
                        }
                        CharacterThumbnail(appearance: appearance, expression: .happy)
                            .frame(width: 72, height: 72)
                            .position(x: game.miloX * geo.size.width, y: geo.size.height - 60)
                            .accessibilityLabel("Milo")
                    }
                    .onChange(of: ctx.date) { _, now in
                        if let last { game.step(now.timeIntervalSince(last)) }
                        last = now
                        if game.isOver && !done { done = true }
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    game.miloX = min(max(v.location.x / geo.size.width, 0.05), 0.95)
                })
            }
            .overlay(alignment: .top) {
                HStack {
                    Label("\(game.score)", systemImage: "star.fill")
                    Spacer()
                    Label("\(game.timeLeft)s", systemImage: "timer")
                }
                .font(.headline.monospacedDigit())
                .padding()
            }
            .overlay {
                if done {
                    VStack(spacing: 12) {
                        Text("Caught \(game.snacks) snack\(game.snacks == 1 ? "" : "s")!").font(.title2.bold())
                        if game.socks > 0 { Text("…and \(game.socks) old shoe\(game.socks == 1 ? "" : "s"). Yuck.").foregroundStyle(.secondary) }
                        Button("Done") { finished(game.reward); dismiss() }.buttonStyle(.borderedProminent)
                    }
                    .padding(24)
                    .background(.regularMaterial, in: .rect(cornerRadius: 20))
                }
            }
            .overlay(alignment: .bottom) {
                if game.elapsed < 3 && !done {
                    Text("Drag to move Milo. Catch snacks, dodge the old shoe!").font(.footnote).padding(.bottom, 110)
                }
            }
            .navigationTitle("Snack Catch")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Stop") { dismiss() } } }
        }
        .interactiveDismissDisabled(!done)
    }
}

private func snackColour(_ symbol: String) -> Color {
    switch symbol {
    case "carrot.fill": .orange
    case "fish.fill": .cyan
    case "birthday.cake.fill": .pink
    default: .green
    }
}

// MARK: - Peekaboo

struct PeekabooView: View {
    var appearance: CharacterAppearance = .default
    let finished: (Double) -> Void
    @State private var game = PeekabooGame()
    @State private var cupLifted = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 30) {
                Text(prompt).font(.title3).multilineTextAlignment(.center).frame(height: 60)
                GeometryReader { geo in
                    let w = geo.size.width / 3
                    ZStack {
                        ForEach(0..<3, id: \.self) { cup in
                            let slot = game.slots[cup]
                            ZStack {
                                if cup == game.miloCup && (cupLifted || game.phase == .won || game.phase == .lost) {
                                    CharacterThumbnail(appearance: appearance, expression: game.phase == .won ? .excited : .happy)
                                        .frame(width: 56, height: 56).offset(y: 24)
                                }
                                Image(systemName: "cup.and.saucer.fill")
                                    .font(.system(size: 70))
                                    .foregroundStyle(.brown)
                                    .offset(y: cupLifted && cup == game.miloCup ? -50 : 0)
                            }
                            .position(x: w * (Double(slot) + 0.5), y: geo.size.height / 2)
                            .onTapGesture { choose(slot) }
                            .accessibilityElement()
                            .accessibilityLabel("Cup \(slot + 1)")
                            .accessibilityAddTraits(.isButton)
                        }
                    }
                }
                .frame(height: 200)
                actions
            }
            .padding()
            .navigationTitle("Peekaboo · round \(game.round)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Stop") { finish() } } }
        }
    }

    private var prompt: String {
        switch game.phase {
        case .showing: "Milo's under this cup. Watch closely!"
        case .shuffling: "Shuffling…"
        case .choosing: "Where's Milo?"
        case .won: "Found them! 🎉"
        case .lost: "Peekaboo! Milo was here."
        }
    }

    @ViewBuilder private var actions: some View {
        switch game.phase {
        case .showing: Button("Shuffle") { Task { await shuffle() } }.buttonStyle(.borderedProminent)
        case .won: Button("Next round") { game.nextRound(); cupLifted = true }.buttonStyle(.borderedProminent)
        case .lost: Button("Done") { finish() }.buttonStyle(.borderedProminent)
        default: EmptyView()
        }
    }

    private func shuffle() async {
        withAnimation { cupLifted = false }
        try? await Task.sleep(for: .milliseconds(400))
        for s in game.startShuffle() {
            withAnimation(.easeInOut(duration: game.swapDuration)) { game.applySwap(s) }
            try? await Task.sleep(for: .seconds(game.swapDuration + 0.05))
        }
        game.finishShuffle()
    }

    private func choose(_ slot: Int) {
        guard game.phase == .choosing else { return }
        withAnimation { game.choose(slot: slot); cupLifted = true }
    }

    private func finish() {
        if game.wins > 0 { finished(game.reward) }
        dismiss()
    }
}
