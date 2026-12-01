import Foundation

/// Everything the creator can offer, loaded from `manifest.json` and validated at launch.
public struct CharacterCatalog: Sendable {
    public enum PartKind: String, Codable, Sendable, CaseIterable { case eyes, mouth, markings, accessory }
    public enum Anchor: String, Codable, Sendable { case face, top }

    /// How a body moves when its idle style is Bounce.
    public enum IdleProfile: String, Codable, Sendable { case bounce, stomp, waddle, hop }

    public struct Body: Sendable, Hashable {
        public let shape: BodyShape
        public let name: String
        public let group: String
        public let face: PixelPoint
        public let top: PixelPoint
        /// Pixels from the face centre to each eye.
        public let eyeSpacing: Int
        public let idle: IdleProfile
        let file: String?

        init(shape: BodyShape, name: String? = nil, group: String = "Blobs", face: PixelPoint, top: PixelPoint,
             eyeSpacing: Int = 6, idle: IdleProfile = .bounce, file: String? = nil) {
            self.shape = shape; self.name = name ?? shape.displayName; self.group = group
            self.face = face; self.top = top; self.eyeSpacing = eyeSpacing; self.idle = idle; self.file = file
        }
    }

    public struct Part: Sendable, Hashable, Identifiable {
        public let id: String
        public let name: String
        public let kind: PartKind
        public let anchor: Anchor
        let file: String?
        /// nil means every body.
        let compatibleBodies: Set<BodyShape>?
        let excludes: [String]
    }

    public static let manifestSchemaVersion = 1

    public let palettes: [Palette]
    public let bodies: [BodyShape: Body]
    /// Bodies in manifest order.
    public let bodyShapes: [BodyShape]
    public let parts: [Part]
    let art: SpriteArt
    /// Problems found while loading. Empty for a healthy bundle.
    public let issues: [String]

    // MARK: Lookup

    public func parts(_ kind: PartKind) -> [Part] { parts.filter { $0.kind == kind } }
    public func part(_ id: String) -> Part? { parts.first { $0.id == id } }
    public func palette(id: String) -> Palette { palettes.first { $0.id == id } ?? palettes[0] }
    public func body(_ shape: BodyShape) -> Body {
        bodies[shape] ?? Self.fallbackBodies[shape] ?? bodies[bodyShapes[0]] ?? Self.fallbackBodies[.blob]!
    }

    /// Bodies grouped for the creator, in manifest order.
    public var bodyGroups: [(name: String, bodies: [BodyShape])] {
        var out: [(name: String, bodies: [BodyShape])] = []
        for s in bodyShapes {
            let g = body(s).group
            if let i = out.firstIndex(where: { $0.name == g }) { out[i].bodies.append(s) } else { out.append((g, [s])) }
        }
        return out
    }

    // MARK: Rules

    static func matches(_ pattern: String, _ id: String) -> Bool {
        pattern.hasSuffix(".*") ? id.hasPrefix(String(pattern.dropLast(1))) : pattern == id
    }

    /// True when either part excludes the other.
    public func conflicts(_ a: String, _ b: String) -> Bool {
        guard a != b else { return false }
        return (part(a)?.excludes.contains { Self.matches($0, b) } ?? false)
            || (part(b)?.excludes.contains { Self.matches($0, a) } ?? false)
    }

    public func fits(_ partID: String, body: BodyShape) -> Bool {
        guard let p = part(partID) else { return false }
        return p.compatibleBodies?.contains(body) ?? true
    }

    /// Why an accessory can't be added to this appearance, or nil if it can.
    public func blockReason(forAccessory id: String, in a: CharacterAppearance) -> String? {
        guard let p = part(id), p.kind == .accessory else { return "Unknown accessory" }
        if !fits(id, body: a.bodyShape) { return "Doesn't fit the \(body(a.bodyShape).name) body" }
        if let other = a.accessoryIDs.first(where: { $0 != id && conflicts(id, $0) }) {
            return "Can't be worn with \(part(other)?.name ?? other)"
        }
        return nil
    }

    /// Repairs any invalid combination. Returns the fixed appearance and a note for each change.
    public func corrected(_ input: CharacterAppearance) -> (appearance: CharacterAppearance, notes: [String]) {
        var a = input
        var notes: [String] = []
        if bodies[a.bodyShape] == nil, let first = bodyShapes.first {
            notes.append("Unknown body \(a.bodyShape.rawValue) replaced"); a.bodyShape = first
        }
        if !palettes.contains(where: { $0.id == a.paletteID }) {
            notes.append("Unknown colour \(a.paletteID) replaced"); a.paletteID = palettes[0].id
        }
        func fix(_ keyPath: WritableKeyPath<CharacterAppearance, String>, _ kind: PartKind) {
            let id = a[keyPath: keyPath]
            if let p = part(id), p.kind == kind, fits(id, body: a.bodyShape) { return }
            let replacement = parts(kind).first { fits($0.id, body: a.bodyShape) }?.id ?? id
            notes.append("\(part(id)?.name ?? id) replaced with \(part(replacement)?.name ?? replacement)")
            a[keyPath: keyPath] = replacement
        }
        fix(\.eyesID, .eyes); fix(\.mouthID, .mouth); fix(\.markingsID, .markings)

        var kept: [String] = []
        for id in a.accessoryIDs where !kept.contains(id) {
            guard let p = part(id), p.kind == .accessory else { notes.append("Removed unknown accessory \(id)"); continue }
            if !fits(id, body: a.bodyShape) { notes.append("Removed \(p.name): doesn't fit the \(body(a.bodyShape).name) body"); continue }
            if let clash = kept.first(where: { conflicts(id, $0) }) {
                notes.append("Removed \(p.name): can't be worn with \(part(clash)?.name ?? clash)"); continue
            }
            kept.append(id)
        }
        a.accessoryIDs = kept

        let clamped = min(max(a.idleSpeed, CharacterAppearance.speedRange.lowerBound), CharacterAppearance.speedRange.upperBound)
        if clamped != a.idleSpeed || !a.idleSpeed.isFinite {
            notes.append("Idle speed adjusted"); a.idleSpeed = a.idleSpeed.isFinite ? clamped : 1.0
        }
        if let outfit = a.outfitPaletteID, !palettes.contains(where: { $0.id == outfit }) {
            a.outfitPaletteID = nil
            notes.append("Unknown outfit colour replaced")
        }
        a.schemaVersion = CharacterAppearance.currentSchemaVersion
        return (a, notes)
    }

    /// A random valid appearance.
    public func randomAppearance<G: RandomNumberGenerator>(using rng: inout G) -> CharacterAppearance {
        let shape = bodyShapes.randomElement(using: &rng)!
        func pick(_ k: PartKind) -> String {
            parts(k).filter { fits($0.id, body: shape) }.randomElement(using: &rng)?.id ?? parts(k)[0].id
        }
        var a = CharacterAppearance(
            bodyShape: shape, paletteID: palettes.randomElement(using: &rng)!.id,
            eyesID: pick(.eyes), mouthID: pick(.mouth), markingsID: pick(.markings),
            accessoryIDs: parts(.accessory).map(\.id).filter { _ in Int.random(in: 0..<3, using: &rng) == 0 }.shuffled(using: &rng),
            idleStyle: [.bounce, .bounce, .float, .still].randomElement(using: &rng)!,
            idleSpeed: 1.0)
        a = corrected(a).appearance
        return a
    }

    public func randomAppearance() -> CharacterAppearance {
        var g = SystemRandomNumberGenerator()
        return randomAppearance(using: &g)
    }
}

// MARK: - Loading and validation

extension CharacterCatalog {
    private struct Manifest: Decodable {
        struct Canvas: Decodable { let width: Int; let height: Int; let groundLine: Int }
        struct PaletteEntry: Decodable {
            let id: String; let name: String?
            let outline: String; let shadow: String; let base: String; let highlight: String; let accent: String
        }
        struct BodyEntry: Decodable {
            struct Anchors: Decodable { let face: [Int]; let top: [Int] }
            let id: String; let name: String?; let group: String?; let idle: String?; let eyeSpacing: Int?
            let file: String?; let anchors: Anchors
        }
        struct PartEntry: Decodable {
            let id: String; let kind: String; let name: String?; let anchor: String?
            let file: String?; let compatibleBodies: [String]?; let excludes: [String]?
        }
        let schemaVersion: Int
        let canvas: Canvas
        let palettes: [PaletteEntry]
        let bodies: [BodyEntry]
        let parts: [PartEntry]
    }

    /// The manifest and sprites bundled with the engine. Loaded once.
    static var bundledResources: URL? { Bundle.module.resourceURL?.appending(path: "CharacterAssets", directoryHint: .isDirectory) }

    public static let bundled: CharacterCatalog = {
        guard let root = bundledResources else { return .fallback(issue: "Engine resources are missing") }
        return load(manifest: root.appending(path: "manifest.json"), artDirectory: root.appending(path: "Sprites", directoryHint: .isDirectory))
    }()

    public static func load(manifest url: URL, artDirectory: URL?) -> CharacterCatalog {
        let data: Data
        do { data = try Data(contentsOf: url) } catch { return .fallback(issue: "Can't read manifest: \(error.localizedDescription)") }
        return load(manifestData: data, artDirectory: artDirectory)
    }

    public static func load(manifestData data: Data, artDirectory: URL?) -> CharacterCatalog {
        let m: Manifest
        do { m = try JSONDecoder().decode(Manifest.self, from: data) } catch {
            return .fallback(issue: "Manifest is not valid JSON for this version: \(error)")
        }
        guard m.schemaVersion <= manifestSchemaVersion else {
            return .fallback(issue: "Manifest schemaVersion \(m.schemaVersion) is newer than supported (\(manifestSchemaVersion))")
        }
        var issues: [String] = []
        if m.canvas.width != CharacterCanvas.size || m.canvas.height != CharacterCanvas.size {
            issues.append("Canvas must be \(CharacterCanvas.size)x\(CharacterCanvas.size)")
        }
        if m.canvas.groundLine != CharacterCanvas.groundLine { issues.append("groundLine \(m.canvas.groundLine) differs from engine (\(CharacterCanvas.groundLine))") }

        var seen = Set<String>()
        func unique(_ id: String) -> Bool {
            if seen.insert(id).inserted { return true }
            issues.append("Duplicate id \(id)"); return false
        }

        var palettes: [Palette] = []
        for p in m.palettes where unique(p.id) {
            let cs = [p.outline, p.shadow, p.base, p.highlight, p.accent].map(RGBA.init(hexString:))
            guard cs.allSatisfy({ $0 != nil }) else { issues.append("Palette \(p.id) has an invalid colour"); continue }
            palettes.append(Palette(id: p.id, name: p.name, outline: cs[0]!, shadow: cs[1]!, base: cs[2]!, highlight: cs[3]!, accent: cs[4]!))
        }
        if palettes.isEmpty { issues.append("No valid palettes"); palettes = fallbackPalettes }

        func point(_ v: [Int], _ what: String) -> PixelPoint? {
            guard v.count == 2, (0..<CharacterCanvas.size).contains(v[0]), (0..<CharacterCanvas.size).contains(v[1]) else {
                issues.append("\(what) must be [x, y] inside the canvas"); return nil
            }
            return PixelPoint(x: v[0], y: v[1])
        }
        var bodies: [BodyShape: Body] = [:]
        var order: [BodyShape] = []
        for b in m.bodies where unique(b.id) {
            guard let shape = BodyShape(id: b.id) else { issues.append("Body \(b.id) should start with body."); continue }
            guard let face = point(b.anchors.face, "\(b.id) face anchor"), let top = point(b.anchors.top, "\(b.id) top anchor") else { continue }
            guard b.file != nil || PlaceholderSprites.canDraw(shape) else {
                issues.append("Body \(b.id) has no art file and no built-in placeholder"); continue
            }
            let idle = b.idle.flatMap(IdleProfile.init(rawValue:))
            if b.idle != nil && idle == nil { issues.append("Body \(b.id) has unknown idle \(b.idle!)") }
            let spacing = b.eyeSpacing ?? 6
            if !(2...14).contains(spacing) { issues.append("Body \(b.id) eyeSpacing must be 2 to 14") }
            bodies[shape] = Body(shape: shape, name: b.name, group: b.group ?? "Other", face: face, top: top,
                                 eyeSpacing: min(max(spacing, 2), 14), idle: idle ?? .bounce, file: b.file)
            order.append(shape)
        }
        if bodies.isEmpty {
            issues.append("Manifest has no usable bodies; using built-in ones")
            bodies = fallbackBodies
            order = [.blob, .round, .cat, .ghost]
        }

        var parts: [Part] = []
        for p in m.parts where unique(p.id) {
            guard let kind = PartKind(rawValue: p.kind) else { issues.append("Part \(p.id) has unknown kind \(p.kind)"); continue }
            guard p.id.hasPrefix(kind == .accessory ? "acc." : "\(kind.rawValue).") else {
                issues.append("Part \(p.id) should start with \(kind == .accessory ? "acc." : "\(kind.rawValue).")"); continue
            }
            let anchor = Anchor(rawValue: p.anchor ?? "face")
            if anchor == nil { issues.append("Part \(p.id) has unknown anchor \(p.anchor ?? "")") }
            var compatible: Set<BodyShape>?
            if let list = p.compatibleBodies {
                compatible = []
                for id in list {
                    if let s = BodyShape(id: id), bodies[s] != nil { compatible?.insert(s) }
                    else { issues.append("Part \(p.id) lists unknown body \(id)") }
                }
            }
            parts.append(Part(id: p.id, name: p.name ?? Palette.defaultName(p.id), kind: kind, anchor: anchor ?? .face,
                              file: p.file, compatibleBodies: compatible, excludes: p.excludes ?? []))
        }
        for p in parts {
            for pattern in p.excludes where !parts.contains(where: { $0.id != p.id && matches(pattern, $0.id) }) {
                issues.append("Part \(p.id) excludes \(pattern), which matches nothing")
            }
        }
        for kind in [PartKind.eyes, .mouth, .markings] where !parts.contains(where: { $0.kind == kind }) {
            issues.append("Manifest needs at least one \(kind.rawValue) part")
            parts += fallbackParts.filter { $0.kind == kind }
        }

        let files = bodies.values.compactMap(\.file) + parts.compactMap(\.file)
        let (art, artIssues) = SpriteArt.load(directory: artDirectory, referenced: Set(files))
        issues += artIssues
        // A body whose art didn't load and has no built-in placeholder can't be drawn: drop it.
        for shape in order {
            guard let b = bodies[shape], let file = b.file, art.indices(base: file) == nil, !PlaceholderSprites.canDraw(shape) else { continue }
            issues.append("Body \(shape.id) has no art file and no built-in placeholder")
            bodies[shape] = nil
        }
        order.removeAll { bodies[$0] == nil }

        let catalog = CharacterCatalog(palettes: palettes, bodies: bodies, bodyShapes: order, parts: parts, art: art, issues: issues)
        let check = catalog.corrected(.default)
        if !check.notes.isEmpty { return catalog.adding(issues: ["Default appearance is invalid: " + check.notes.joined(separator: "; ")]) }
        return catalog
    }

    private func adding(issues more: [String]) -> CharacterCatalog {
        CharacterCatalog(palettes: palettes, bodies: bodies, bodyShapes: bodyShapes, parts: parts, art: art, issues: issues + more)
    }

    // Used only when the manifest can't be read, so the app still shows Milo.
    static let fallbackPalettes = [Palette("palette.mint", 0x1E4D3B, 0x3E8E6A, 0x6CC9A1, 0xB8F2D6, 0xF7A072)]
    static let fallbackBodies: [BodyShape: Body] = [
        .blob: Body(shape: .blob, face: .init(x: 32, y: 44), top: .init(x: 32, y: 33)),
        .round: Body(shape: .round, face: .init(x: 32, y: 40), top: .init(x: 32, y: 24)),
        .cat: Body(shape: .cat, face: .init(x: 32, y: 43), top: .init(x: 32, y: 28)),
        .ghost: Body(shape: .ghost, face: .init(x: 32, y: 36), top: .init(x: 32, y: 21)),
    ]
    static let fallbackParts = [
        Part(id: "eyes.dot", name: "Dot", kind: .eyes, anchor: .face, file: nil, compatibleBodies: nil, excludes: []),
        Part(id: "mouth.default", name: "Classic", kind: .mouth, anchor: .face, file: nil, compatibleBodies: nil, excludes: []),
        Part(id: "markings.none", name: "None", kind: .markings, anchor: .face, file: nil, compatibleBodies: nil, excludes: []),
    ]
    static func fallback(issue: String) -> CharacterCatalog {
        CharacterCatalog(palettes: fallbackPalettes, bodies: fallbackBodies, bodyShapes: [.blob, .round, .cat, .ghost],
                         parts: fallbackParts, art: SpriteArt(), issues: [issue])
    }
}
