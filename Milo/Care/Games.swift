import Foundation

/// Deterministic random numbers, so games can be tested.
struct GameRandom: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

/// Snack Catch: move Milo left and right to catch falling snacks; avoid the old shoe.
/// Positions are 0...1 across the play area; time is seconds.
struct SnackCatchGame {
    struct Item: Identifiable, Equatable {
        let id: Int
        var x: Double
        var y: Double          // 0 at the top, 1 at Milo's mouth
        let isSock: Bool        // the thing to dodge (drawn as an old shoe)
        let symbol: String      // SF Symbol name
    }

    static let duration: Double = 30
    static let catchWidth: Double = 0.16

    private(set) var items: [Item] = []
    private(set) var elapsed: Double = 0
    private(set) var score = 0
    private(set) var snacks = 0
    private(set) var socks = 0
    var miloX: Double = 0.5
    private var rng: GameRandom
    private var nextID = 0
    private var untilSpawn: Double = 0.4

    init(seed: UInt64 = UInt64(Date.now.timeIntervalSince1970)) { rng = GameRandom(seed: seed) }

    var isOver: Bool { elapsed >= Self.duration }
    var timeLeft: Int { max(0, Int((Self.duration - elapsed).rounded(.up))) }
    /// Falling speed rises over the game.
    var speed: Double { 0.45 + 0.35 * min(elapsed / Self.duration, 1) }

    mutating func step(_ dt: Double) {
        guard !isOver, dt > 0 else { return }
        let dt = min(dt, 0.1)
        elapsed += dt
        untilSpawn -= dt
        if untilSpawn <= 0 {
            let sock = Double.random(in: 0..<1, using: &rng) < 0.2
            items.append(Item(id: nextID, x: Double.random(in: 0.08...0.92, using: &rng), y: 0, isSock: sock,
                              symbol: sock ? "shoe.fill" : ["carrot.fill", "fish.fill", "birthday.cake.fill", "leaf.fill"].randomElement(using: &rng)!))
            nextID += 1
            untilSpawn = Double.random(in: 0.45...0.9, using: &rng) * (1.1 - 0.4 * elapsed / Self.duration)
        }
        var kept: [Item] = []
        for var item in items {
            item.y += speed * dt
            if item.y >= 1 {
                if abs(item.x - miloX) <= Self.catchWidth {
                    if item.isSock { socks += 1; score = max(0, score - 2) } else { snacks += 1; score += 1 }
                }
                continue   // caught or missed: gone either way
            }
            kept.append(item)
        }
        items = kept
    }

    /// What finishing gives Milo.
    var reward: (happiness: Double, hunger: Double) { (Double(10 + min(score, 20)), Double(min(snacks, 10) * 2)) }
}

/// Peekaboo: Milo hides under one of three cups, the cups swap places, and you find him. Each round is faster.
struct PeekabooGame {
    enum Phase: Equatable { case showing, shuffling, choosing, won, lost }

    private(set) var round = 1
    private(set) var phase = Phase.showing
    /// Which slot (0...2) each cup is in; cups keep their identity as they move.
    private(set) var slots = [0, 1, 2]
    /// The cup Milo is under.
    private(set) var miloCup: Int
    private(set) var swaps: [(Int, Int)] = []
    private var rng: GameRandom

    init(seed: UInt64 = UInt64(Date.now.timeIntervalSince1970)) {
        rng = GameRandom(seed: seed)
        miloCup = Int.random(in: 0...2, using: &rng)
    }

    var swapCount: Int { 2 + round * 2 }
    /// Seconds per swap: faster each round, with a floor so it stays fair.
    var swapDuration: Double { max(0.18, 0.55 - Double(round - 1) * 0.07) }
    var miloSlot: Int { slots[miloCup] }

    /// Plans this round's swaps (pairs of slots).
    mutating func startShuffle() -> [(Int, Int)] {
        guard phase == .showing else { return swaps }
        swaps = (0..<swapCount).map { _ in
            let a = Int.random(in: 0...2, using: &rng)
            return (a, (a + Int.random(in: 1...2, using: &rng)) % 3)
        }
        phase = .shuffling
        return swaps
    }

    /// Applies one planned swap: the cups in those two slots trade places.
    mutating func applySwap(_ s: (Int, Int)) {
        for i in slots.indices {
            if slots[i] == s.0 { slots[i] = s.1 } else if slots[i] == s.1 { slots[i] = s.0 }
        }
    }

    mutating func finishShuffle() { if phase == .shuffling { phase = .choosing } }

    /// The player taps the cup in `slot`.
    @discardableResult
    mutating func choose(slot: Int) -> Bool {
        guard phase == .choosing else { return false }
        let right = slot == miloSlot
        phase = right ? .won : .lost
        return right
    }

    mutating func nextRound() {
        guard phase == .won else { return }
        round += 1
        phase = .showing
        miloCup = Int.random(in: 0...2, using: &rng)
    }

    /// Rounds won so far.
    var wins: Int { phase == .won ? round : round - 1 }
    var reward: Double { Double(min(wins * 5, 25)) }
}
