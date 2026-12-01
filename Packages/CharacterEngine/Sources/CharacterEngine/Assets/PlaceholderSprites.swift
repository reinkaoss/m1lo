import Foundation

protocol SpriteProviding: Sendable {
    func layers(for a: CharacterAppearance, expression: CharacterExpression, pose: CharacterPose) -> [SpriteLayer]
}

/// Uses hand-drawn PNGs where the catalogue has them and code-drawn placeholders for everything else,
/// so missing art never blocks development.
struct CatalogSpriteLibrary: SpriteProviding {
    let catalog: CharacterCatalog
    private let placeholder = PlaceholderSprites()

    func layers(for a: CharacterAppearance, expression e: CharacterExpression, pose: CharacterPose) -> [SpriteLayer] {
        let body = catalog.body(a.bodyShape)
        let origin = PixelPoint(x: CharacterCanvas.size / 2, y: CharacterCanvas.size / 2)
        func anchored(_ base: String?, _ state: String?, at p: PixelPoint, dx: Int = 0) -> [UInt8]? {
            catalog.art.indices(base: base, state: state).map { Grid.shift($0, dx: p.x - origin.x + dx, dy: p.y - origin.y) }
        }

        var out: [SpriteLayer] = []
        let bodyPx = catalog.art.indices(base: body.file, state: pose.frame == 1 ? "idle1" : nil)
            ?? placeholder.body(a.bodyShape, frame: pose.frame)
        out.append(SpriteLayer(id: a.bodyShape.id, kind: .body, indices: bodyPx, paletteSource: .character))

        if a.markingsID != "markings.none" {
            let px = anchored(catalog.part(a.markingsID)?.file, nil, at: body.face) ?? placeholder.markings(a.markingsID, face: body.face)
            out.append(SpriteLayer(id: a.markingsID, kind: .markings, indices: px, paletteSource: .character, clipsToBody: true))
        }

        let eyeState = (pose.eyesClosed || e == .sleepy) ? "blink" : e.rawValue
        let eyes = anchored(catalog.part(a.eyesID)?.file, eyeState, at: body.face, dx: pose.lookOffset)
            ?? placeholder.eyes(a.eyesID, face: body.face, spacing: body.eyeSpacing, expression: e, pose: pose)
        out.append(SpriteLayer(id: a.eyesID, kind: .eyes, indices: eyes, paletteSource: .fixed(FixedPalettes.features)))

        let mouthState = (e == .talking && pose.mouthFrame == 1) ? "talk1" : e.rawValue
        let mouth = anchored(catalog.part(a.mouthID)?.file, mouthState, at: body.face)
            ?? placeholder.mouth(a.mouthID, face: body.face, expression: e, pose: pose)
        out.append(SpriteLayer(id: a.mouthID, kind: .mouth, indices: mouth, paletteSource: .fixed(FixedPalettes.features)))

        for id in a.accessoryIDs {
            let part = catalog.part(id)
            let anchor = part?.anchor == .face ? body.face : body.top
            if let px = anchored(part?.file, nil, at: anchor) {
                out.append(SpriteLayer(id: id, kind: .accessory, indices: px, paletteSource: .character))
            } else if let drawn = placeholder.accessory(id, top: body.top, face: body.face, spacing: body.eyeSpacing) {
                out.append(SpriteLayer(id: id, kind: .accessory, indices: drawn.px, paletteSource: drawn.palette))
            }
        }

        out.append(SpriteLayer(id: "effect.\(e.rawValue)", kind: .effect, indices: placeholder.effect(e),
                               paletteSource: .fixed(FixedPalettes.features)))
        return out
    }
}

struct Grid {
    let n: Int
    var px: [UInt8]
    init(_ n: Int = CharacterCanvas.size) { self.n = n; px = [UInt8](repeating: 0, count: n * n) }
    mutating func set(_ x: Int, _ y: Int, _ s: PaletteSlot) {
        if x >= 0, y >= 0, x < n, y < n { px[y * n + x] = s.rawValue }
    }
    mutating func rect(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ s: PaletteSlot) {
        guard w > 0, h > 0 else { return }
        for yy in y..<(y + h) { for xx in x..<(x + w) { set(xx, yy, s) } }
    }
    /// Moves a full-canvas layer, dropping anything pushed off the edge.
    static func shift(_ src: [UInt8], dx: Int, dy: Int, n: Int = CharacterCanvas.size) -> [UInt8] {
        if dx == 0 && dy == 0 { return src }
        var out = [UInt8](repeating: 0, count: n * n)
        for y in 0..<n { for x in 0..<n where src[y * n + x] != 0 {
            let nx = x + dx, ny = y + dy
            if nx >= 0, ny >= 0, nx < n, ny < n { out[ny * n + nx] = src[y * n + x] }
        } }
        return out
    }
}

/// Programmatic placeholder art, drawn relative to the body's anchors.
struct PlaceholderSprites: Sendable {
    private let n = CharacterCanvas.size

    // MARK: Body

    static let builtIn: Set<BodyShape> = [.blob, .round, .cat, .ghost, .dino, .axolotl, .fox, .penguin, .frog]
    static func canDraw(_ shape: BodyShape) -> Bool { builtIn.contains(shape) }

    /// The silhouette. `frame` (0 or 1) animates tails, gills, flippers and throats.
    func inside(_ shape: BodyShape, _ x: Double, _ y: Double, frame: Int = 0) -> Bool {
        func ell(_ cx: Double, _ cy: Double, _ rx: Double, _ ry: Double) -> Bool {
            let dx = (x - cx) / rx, dy = (y - cy) / ry
            return dx * dx + dy * dy <= 1
        }
        func rect(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> Bool { x >= x0 && x <= x1 && y >= y0 && y <= y1 }
        let f = Double(frame)
        switch shape {
        case .blob:  return ell(32, 46, 21, 13)
        case .round: return ell(32, 41, 17, 17)
        case .cat:   // round head plus two ear wedges
            return ell(32, 43, 15, 15) || (y >= 22 && y <= 34 && abs(abs(x - 32) - 12) <= (y - 22) / 3)
        case .ghost:
            if y <= 36 { return ell(32, 36, 15, 15) }
            let hem: Double = (Int(x) / 4) % 2 == 0 ? 0 : 3
            return abs(x - 32) <= 15 && y <= 55 - hem
        case .dino:   // body, neck, head, tail, legs and back spikes; the tail lifts on frame 1
            let spikes = [20.0, 26, 32].contains { cx in y >= 30 && y <= 37 && abs(x - cx) <= (y - 30) / 1.6 }
            return ell(28, 46, 16, 11) || ell(38, 38, 7, 8) || ell(42, 31, 9, 8) || spikes
                || ell(13, 47 - f, 8, 4) || ell(7, 45 - f, 4, 2.5)
                || rect(20, 52, 24, 58) || rect(32, 52, 36, 58)
        case .axolotl:   // wide head with three feathery gills each side that wiggle
            if ell(32, 43, 18, 12) || rect(24, 50, 28, 56) || rect(36, 50, 40, 56) { return true }
            for side in [-1.0, 1.0] {
                for (i, tip) in [(0.0, 30.0), (1, 36), (2, 42)].enumerated() {
                    let tx = 32 + side * (21 + (i.isMultiple(of: 2) ? 0 : 1)), ty = tip.1 - (i == 1 ? f : 0)
                    let bx = 32 + side * 14, by = 38 + Double(i) * 2
                    let t = ((x - bx) * (tx - bx) + (y - by) * (ty - by)) / ((tx - bx) * (tx - bx) + (ty - by) * (ty - by))
                    if t >= 0 && t <= 1 {
                        let px = bx + t * (tx - bx), py = by + t * (ty - by)
                        if (x - px) * (x - px) + (y - py) * (y - py) <= 1.6 { return true }
                    }
                }
            }
            return false
        case .fox:   // head, tall pointed ears, body and a bushy tail that swishes
            return ell(32, 42, 14, 13) || ell(32, 52, 11, 6)
                || (y >= 19 && y <= 33 && abs(abs(x - 32) - 10) <= (y - 19) / 2.6)
                || ell(50, 49 - f, 7, 4.5) || ell(55, 45 - f, 3.5, 3)
        case .penguin:   // tall oval, flippers that flap, feet
            return ell(32, 40, 12, 17) || ell(19, 42 - f, 3, 6) || ell(45, 42 - f, 3, 6)
                || rect(25, 55, 30, 58) || rect(34, 55, 39, 58)
        case .frog:   // wide and low, with two eye bumps
            return ell(32, 49, 20, 9) || ell(24, 41, 5, 4.5) || ell(40, 41, 5, 4.5)
        default:
            return false
        }
    }

    func body(_ shape: BodyShape, frame: Int = 0) -> [UInt8] {
        func at(_ x: Int, _ y: Int) -> Bool {
            x >= 0 && y >= 0 && x < n && y <= CharacterCanvas.groundLine && inside(shape, Double(x) + 0.5, Double(y) + 0.5, frame: frame)
        }
        var g = Grid(n)
        for y in 0..<n {
            for x in 0..<n where at(x, y) {
                let edge = !at(x - 1, y) || !at(x + 1, y) || !at(x, y - 1) || !at(x, y + 1)
                let slot: PaletteSlot
                if edge { slot = .outline }
                else if !at(x + 2, y + 2) || !at(x, y + 3) { slot = .shadow }
                else if !at(x - 3, y - 3) { slot = .highlight }
                else { slot = .base }
                g.set(x, y, slot)
            }
        }
        // Body-specific details.
        switch shape {
        case .frog where frame == 1:   // throat puff
            for y in 50...54 { for x in 28...36 where at(x, y) {
                let dx = Double(x - 32) / 4.5, dy = Double(y - 52) / 2.5
                if dx * dx + dy * dy <= 1 { g.set(x, y, .highlight) }
            } }
        case .penguin:   // white chest (the belly below is left for markings)
            for y in 27...40 { for x in 22...42 where at(x, y) {
                let dx = Double(x - 32) / 8, dy = Double(y - 34) / 6
                if dx * dx + dy * dy <= 1 { g.set(x, y, .highlight) }
            } }
        case .axolotl:   // gill tips in the accent colour
            for (x, y) in [(10, 30), (11, 35), (10, 42), (53, 30), (52, 35), (53, 42)] where at(x, y) { g.set(x, y, .accent) }
        default: break
        }
        return g.px
    }

    // MARK: Markings (character palette, clipped to the body)

    func markings(_ id: String, face f: PixelPoint) -> [UInt8] {
        var g = Grid(n)
        switch id {
        case "markings.belly":
            for y in (f.y + 7)...(f.y + 13) {
                for x in (f.x - 8)...(f.x + 8) {
                    let dx = Double(x - f.x) / 8, dy = Double(y - f.y - 11) / 4
                    if dx * dx + dy * dy <= 1 { g.set(x, y, .highlight) }
                }
            }
        case "markings.spots":
            for (x, y) in [(f.x - 11, f.y - 7), (f.x + 9, f.y - 9), (f.x + 12, f.y + 3), (f.x - 13, f.y + 4)] {
                g.rect(x, y, 2, 2, .shadow); g.set(x + 2, y + 1, .shadow); g.set(x, y + 2, .shadow)
            }
        case "markings.cheeks":
            for side in [-1, 1] { g.rect(f.x + side * 9 - 1, f.y + 2, 3, 1, .accent) }
        default: break
        }
        return g.px
    }

    // MARK: Eyes (fixed feature palette)

    func eyes(_ id: String, face f: PixelPoint, spacing: Int = 6, expression e: CharacterExpression, pose p: CharacterPose) -> [UInt8] {
        var g = Grid(n)
        for side in [-1, 1] {
            let x = f.x + side * spacing + p.lookOffset, y = f.y - 2
            if p.eyesClosed || e == .sleepy { g.rect(x - 1, y + 1, 3, 1, .outline); continue }
            switch e {
            case .happy, .excited:
                g.set(x - 1, y + 1, .outline); g.set(x, y, .outline); g.set(x + 1, y + 1, .outline)
            case .surprised:
                g.rect(x - 1, y - 1, 3, 3, .outline); g.set(x - 1, y - 1, .highlight)
            case .sad:
                g.rect(x - 1, y, 2, 2, .outline); g.set(side < 0 ? x - 2 : x + 1, y - 2, .outline)
            case .focused:
                g.rect(x - 1, y, 2, 2, .outline); g.rect(x - 2, y - 2, 4, 1, .outline)
            case .thinking:
                g.rect(x, y - 2, 2, 3, .outline); g.set(x, y - 2, .highlight)
            default:   // idle, talking: this is where the eye style shows
                switch id {
                case "eyes.round":
                    g.rect(x - 1, y - 1, 3, 3, .outline); g.rect(x, y - 2, 1, 5, .outline); g.rect(x - 2, y, 5, 1, .outline)
                    g.set(x - 1, y - 1, .highlight)
                case "eyes.sparkle":
                    g.rect(x - 1, y - 1, 3, 3, .outline); g.set(x - 1, y - 1, .highlight); g.set(x + 1, y + 1, .highlight)
                    g.set(x + 2, y - 2, .accent)
                default:
                    g.rect(x - 1, y - 1, 2, 3, .outline); g.set(x - 1, y - 1, .highlight)
                }
            }
        }
        return g.px
    }

    // MARK: Mouth (fixed feature palette)

    func mouth(_ id: String, face f: PixelPoint, expression e: CharacterExpression, pose p: CharacterPose) -> [UInt8] {
        var g = Grid(n)
        let x = f.x, y = f.y + 4
        switch e {
        case .idle where id == "mouth.cat", .happy where id == "mouth.cat":
            g.set(x - 2, y, .outline); g.set(x - 1, y + 1, .outline); g.set(x, y, .outline)
            g.set(x + 1, y + 1, .outline); g.set(x + 2, y, .outline)
        case .idle:
            g.set(x - 1, y, .outline); g.set(x, y + 1, .outline); g.set(x + 1, y, .outline)
        case .happy:
            g.set(x - 2, y, .outline); g.rect(x - 1, y + 1, 3, 1, .outline); g.set(x + 2, y, .outline)
        case .excited:
            g.rect(x - 2, y, 5, 1, .outline); g.rect(x - 1, y + 1, 3, 1, .base); g.rect(x - 1, y + 2, 3, 1, .outline)
        case .surprised:
            g.rect(x - 1, y, 3, 3, .outline); g.set(x, y + 1, .base)
        case .sad:
            g.rect(x - 1, y, 3, 1, .outline); g.set(x - 2, y + 1, .outline); g.set(x + 2, y + 1, .outline)
        case .talking:
            g.rect(x - 1, y, 3, p.mouthFrame == 0 ? 1 : 2, .outline)
            if p.mouthFrame == 1 { g.set(x, y + 1, .base) }
        case .sleepy:   g.rect(x, y, 2, 1, .outline)
        case .thinking: g.rect(x + 1, y, 3, 1, .outline)
        case .focused:  g.rect(x - 1, y, 3, 1, .outline)
        }
        if id == "mouth.fang", [.idle, .happy, .talking].contains(e) {
            g.set(x + 1, y + (e == .idle ? 1 : 2), .highlight)
        }
        return g.px
    }

    // MARK: Accessories

    func accessory(_ id: String, top t: PixelPoint, face f: PixelPoint, spacing: Int = 6) -> (px: [UInt8], palette: PaletteSource)? {
        var g = Grid(n)
        switch id {
        case "acc.leaf":
            g.rect(t.x, t.y - 4, 1, 4, .shadow); g.rect(t.x + 1, t.y - 6, 4, 2, .base)
            g.rect(t.x + 1, t.y - 7, 3, 1, .outline); g.set(t.x + 2, t.y - 6, .highlight)
            return (g.px, .fixed(FixedPalettes.leaf))
        case "acc.bow":
            let x = t.x + 7, y = t.y + 2
            g.rect(x - 3, y - 2, 3, 5, .outline); g.rect(x + 1, y - 2, 3, 5, .outline)
            g.rect(x - 2, y - 1, 2, 3, .accent); g.rect(x + 1, y - 1, 2, 3, .accent)
            g.rect(x - 1, y - 1, 2, 3, .outline); g.set(x, y, .accent)
            return (g.px, .character)
        case "acc.hat.cap":
            for row in 0..<5 {
                let half = 4 + row
                g.rect(t.x - half, t.y - 5 + row, half * 2 + 1, 1, row == 0 ? .outline : .base)
                g.set(t.x - half, t.y - 5 + row, .outline); g.set(t.x + half, t.y - 5 + row, .outline)
            }
            g.rect(t.x - 3, t.y - 4, 3, 1, .highlight)
            g.rect(t.x - 9, t.y, 23, 1, .outline); g.rect(t.x + 9, t.y - 1, 5, 1, .shadow)
            return (g.px, .fixed(FixedPalettes.cap))
        case "acc.hat.crown":
            g.rect(t.x - 6, t.y - 3, 13, 3, .base); g.rect(t.x - 6, t.y, 13, 1, .shadow)
            for dx in [-6, 0, 6] { g.rect(t.x + dx - 1, t.y - 5, 3, 2, .base); g.set(t.x + dx, t.y - 6, .highlight) }
            g.set(t.x, t.y - 2, .accent); g.set(t.x - 4, t.y - 2, .accent); g.set(t.x + 4, t.y - 2, .accent)
            return (g.px, .fixed(FixedPalettes.gold))
        case "acc.glasses":
            for side in [-1, 1] {
                let cx = f.x + side * max(spacing, 4), cy = f.y - 2
                g.rect(cx - 3, cy - 3, 7, 1, .outline); g.rect(cx - 3, cy + 3, 7, 1, .outline)
                g.rect(cx - 3, cy - 3, 1, 7, .outline); g.rect(cx + 3, cy - 3, 1, 7, .outline)
            }
            g.rect(f.x - 2, f.y - 3, 5, 1, .outline)
            return (g.px, .fixed(FixedPalettes.glasses))
        default:
            return nil
        }
    }

    // MARK: Effects

    func effect(_ e: CharacterExpression) -> [UInt8] {
        var fx = Grid(n)
        switch e {
        case .sleepy:
            fx.rect(48, 12, 4, 1, .accent); fx.set(50, 13, .accent); fx.set(49, 14, .accent); fx.rect(48, 15, 4, 1, .accent)
        case .thinking:
            fx.rect(46, 20, 2, 2, .accent); fx.rect(50, 17, 2, 2, .accent); fx.rect(54, 14, 2, 2, .accent)
        case .excited:
            for (x, y) in [(12, 22), (52, 24)] { fx.rect(x - 1, y, 3, 1, .accent); fx.rect(x, y - 1, 1, 3, .accent) }
        default: break
        }
        return fx.px
    }
}
