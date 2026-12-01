import Foundation

struct CharacterPose: Hashable, Sendable {
    var bounce: Int        // sprite pixels; negative = up. Applied as a view offset.
    var eyesClosed: Bool
    var mouthFrame: Int
    var lookOffset: Int
    /// Alternates 0/1 to animate body details (tails, gills, flippers, throats).
    var frame: Int = 0
    /// Sideways sprite pixels, for waddling. Applied as a view offset.
    var sway: Int = 0
    static let rest = CharacterPose(bounce: 0, eyesClosed: false, mouthFrame: 0, lookOffset: 0)
}

/// Pure function of time -> pose: deterministic, testable, instantly interruptible.
struct CharacterAnimator: Sendable {
    var style: IdleStyle
    var speed: Double
    var profile: CharacterCatalog.IdleProfile = .bounce

    func pose(at t: TimeInterval, expression e: CharacterExpression, reduceMotion: Bool) -> CharacterPose {
        let base: Double
        switch e {
        case .excited: base = 0.5
        case .happy: base = 0.8
        case .sleepy, .sad: base = 3.0
        default:
            switch (style, profile) {
            case (.float, _): base = 3.2
            case (_, .stomp): base = 1.4
            case (_, .waddle): base = 1.0
            case (_, .hop): base = 2.2
            default: base = 1.6
            }
        }
        let period = base / min(max(speed, 0.5), 2.0)
        let phase = t.truncatingRemainder(dividingBy: period) / period
        var bounce = 0
        var sway = 0
        if !reduceMotion && style != .still {
            switch e {
            case .happy, .excited: bounce = phase < 0.25 ? -2 : (phase < 0.5 ? -1 : 0)  // hop
            case .sad, .sleepy:    bounce = phase < 0.5 ? 0 : 1                          // droop
            default:
                switch (style, profile) {
                case (.bounce, .stomp):  bounce = phase < 0.12 ? 1 : 0                                  // heavy step
                case (.bounce, .waddle): sway = phase < 0.5 ? -1 : 1; bounce = (phase.truncatingRemainder(dividingBy: 0.5) < 0.25) ? -1 : 0
                case (.bounce, .hop):    bounce = phase < 0.1 ? -3 : (phase < 0.2 ? -2 : (phase < 0.3 ? -1 : 0))
                default:                 bounce = phase < 0.5 ? 0 : -1                                  // idle bob
                }
            }
        }
        let eyesClosed = e == .sleepy || t.truncatingRemainder(dividingBy: 4.2) < 0.15
        let mouthFrame = e == .talking ? Int(t * 8) % 2 : 0
        let lp = t.truncatingRemainder(dividingBy: 11)
        let look = (e == .idle && !reduceMotion) ? (lp > 7 && lp < 8.2 ? -1 : (lp >= 8.2 && lp < 9.4 ? 1 : 0)) : 0
        let frame = (reduceMotion || style == .still) ? 0 : Int(t / 0.7) % 2
        return CharacterPose(bounce: bounce, eyesClosed: eyesClosed, mouthFrame: mouthFrame, lookOffset: look, frame: frame, sway: sway)
    }
}
