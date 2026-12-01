import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import CharacterEngine

private let catalog = CharacterCatalog.bundled
private let n = CharacterCanvas.size

@MainActor
struct RendererTests {
    @Test(arguments: CharacterExpression.allCases)
    func rendersAtCanvasSize(e: CharacterExpression) {
        let img = CharacterRenderer().stillImage(for: .default, expression: e)
        #expect(img?.width == 64 && img?.height == 64)
    }

    @Test(arguments: CharacterCatalog.bundled.bodyShapes)
    func hardAlphaOnly(shape: BodyShape) {
        var a = CharacterAppearance.default; a.bodyShape = shape
        let bmp = CharacterRenderer().bitmap(for: catalog.corrected(a).appearance, expression: .excited, pose: .rest)
        #expect(bmp.pixels.allSatisfy { $0.a == 0 || $0.a == 255 })
    }

    @Test func deterministic() {
        let x = CharacterRenderer().bitmap(for: .default, expression: .happy, pose: .rest)
        let y = CharacterRenderer().bitmap(for: .default, expression: .happy, pose: .rest)
        #expect(x.fingerprint == y.fingerprint)   // pin a golden value once art is approved
    }

    @Test func integerLayout() {
        let l = PixelLayout(canvas: 64, available: CGSize(width: 440, height: 400), displayScale: 3, fill: 0.8)
        #expect(l.pixelScale == 15 && l.sidePoints == 320)
    }

    @Test func paletteChangesColours() {
        var a = CharacterAppearance.default
        let mint = CharacterRenderer().bitmap(for: a, expression: .idle, pose: .rest)
        a.paletteID = "palette.berry"
        let berry = CharacterRenderer().bitmap(for: a, expression: .idle, pose: .rest)
        #expect(mint.fingerprint != berry.fingerprint)
    }
}

struct CatalogTests {
    @Test func bundledManifestIsHealthy() {
        #expect(catalog.issues == [])
        #expect(catalog.palettes.count >= 8)
        #expect(catalog.bodies.count == 9 && catalog.bodyShapes.count == 9)
        #expect(catalog.parts(.eyes).count >= 3)
        #expect(catalog.parts(.mouth).count >= 3)
        #expect(catalog.parts(.markings).count >= 3)
        #expect(catalog.parts(.accessory).count >= 4)
        #expect(catalog.corrected(.default).notes.isEmpty)
    }

    @Test func incompatibleAccessoryRemovedWhenBodyChanges() {
        var a = CharacterAppearance.default
        a.accessoryIDs = ["acc.hat.crown", "acc.bow"]
        a.bodyShape = .cat
        let (fixed, notes) = catalog.corrected(a)
        #expect(fixed.accessoryIDs == ["acc.bow"])
        #expect(notes.count == 1 && notes[0].contains("Crown"))
    }

    @Test func exclusionsKeepTheFirstChoice() {
        var a = CharacterAppearance.default
        a.accessoryIDs = ["acc.hat.cap", "acc.hat.crown", "acc.leaf", "acc.glasses"]
        #expect(catalog.corrected(a).appearance.accessoryIDs == ["acc.hat.cap", "acc.glasses"])
        #expect(catalog.conflicts("acc.leaf", "acc.hat.crown"))
        #expect(!catalog.conflicts("acc.bow", "acc.glasses"))
    }

    @Test func blockReasons() {
        var a = CharacterAppearance.default   // wears the leaf
        #expect(catalog.blockReason(forAccessory: "acc.hat.cap", in: a)?.contains("Leaf") == true)
        #expect(catalog.blockReason(forAccessory: "acc.bow", in: a)?.contains("Leaf") == true)
        a.bodyShape = .cat
        #expect(catalog.blockReason(forAccessory: "acc.hat.crown", in: a)?.contains("Cat") == true)
    }

    @Test func unknownIDsAndBadSpeedAreRepaired() {
        var a = CharacterAppearance.default
        a.paletteID = "palette.nope"; a.eyesID = "mouth.default"; a.accessoryIDs = ["acc.ufo"]; a.idleSpeed = 9
        let fixed = catalog.corrected(a).appearance
        #expect(fixed.paletteID == catalog.palettes[0].id)
        #expect(catalog.part(fixed.eyesID)?.kind == .eyes)
        #expect(fixed.accessoryIDs.isEmpty)
        #expect(fixed.idleSpeed == 2.0)
    }

    @Test func randomAppearancesAreAlwaysValid() {
        var rng = SeededGenerator(seed: 42)
        for _ in 0..<500 {
            let a = catalog.randomAppearance(using: &rng)
            #expect(catalog.corrected(a).notes.isEmpty)
        }
    }

    @Test func futureManifestFallsBackSafely() {
        let json = #"{"schemaVersion": 9, "canvas": {"width":64,"height":64,"groundLine":58}, "palettes": [], "bodies": [], "parts": []}"#
        let c = CharacterCatalog.load(manifestData: Data(json.utf8), artDirectory: nil)
        #expect(c.issues.first?.contains("newer") == true)
        #expect(!c.palettes.isEmpty && c.bodies.count == 4)
    }

    @Test func manifestProblemsAreReported() {
        let json = #"""
        {"schemaVersion": 1, "canvas": {"width":64,"height":64,"groundLine":58},
         "palettes": [{"id":"palette.a","outline":"#000000","shadow":"#111111","base":"#222222","highlight":"#333333","accent":"nope"}],
         "bodies": [{"id":"body.blob","anchors":{"face":[32,44],"top":[32,33]}}, {"id":"body.blob","anchors":{"face":[1,1],"top":[1,1]}}],
         "parts": [{"id":"eyes.dot","kind":"eyes"}, {"id":"acc.x","kind":"accessory","compatibleBodies":["body.moon"],"excludes":["acc.none.*"]}]}
        """#
        let issues = CharacterCatalog.load(manifestData: Data(json.utf8), artDirectory: nil).issues.joined(separator: "\n")
        for fragment in ["invalid colour", "Duplicate id body.blob", "unknown body body.moon", "matches nothing", "at least one mouth"] {
            #expect(issues.contains(fragment), "missing: \(fragment)")
        }
    }
}

/// "Every valid combination renders without gaps or misaligned layers."
@MainActor
struct CombinationTests {
    let library = CatalogSpriteLibrary(catalog: catalog)

    private func mask(_ px: [UInt8]) -> [Bool] { px.map { $0 != 0 } }
    private func near(_ m: [Bool], _ x: Int, _ y: Int, _ r: Int) -> Bool {
        for yy in max(0, y - r)...min(n - 1, y + r) { for xx in max(0, x - r)...min(n - 1, x + r) where m[yy * n + xx] { return true } }
        return false
    }

    @Test(arguments: CharacterCatalog.bundled.bodyShapes)
    func featuresSitOnTheBody(shape: BodyShape) {
        for eyes in catalog.parts(.eyes) { for mouth in catalog.parts(.mouth) { for e in CharacterExpression.allCases {
            for pose in [CharacterPose.rest, .init(bounce: 0, eyesClosed: true, mouthFrame: 1, lookOffset: -1),
                         .init(bounce: 0, eyesClosed: false, mouthFrame: 0, lookOffset: 1)] {
                var a = CharacterAppearance.default
                a.bodyShape = shape; a.eyesID = eyes.id; a.mouthID = mouth.id; a.accessoryIDs = []
                let layers = library.layers(for: a, expression: e, pose: pose)
                let body = mask(layers.first { $0.kind == .body }!.indices)
                for layer in layers where layer.kind == .eyes || layer.kind == .mouth {
                    let off = layer.indices.indices.filter { layer.indices[$0] != 0 && !body[$0] }
                    #expect(off.isEmpty, "\(layer.id) off the \(shape) body for \(e)")
                    #expect(layer.indices.contains { $0 != 0 }, "\(layer.id) is empty for \(e)")
                }
            }
        } } }
    }

    @Test(arguments: CharacterCatalog.bundled.bodyShapes)
    func markingsAreVisible(shape: BodyShape) {
        for m in catalog.parts(.markings) where m.id != "markings.none" {
            var a = CharacterAppearance.default; a.bodyShape = shape; a.markingsID = m.id; a.accessoryIDs = []
            var plain = a; plain.markingsID = "markings.none"
            let r = CharacterRenderer()
            #expect(r.bitmap(for: a, expression: .idle, pose: .rest) != r.bitmap(for: plain, expression: .idle, pose: .rest),
                    "\(m.id) is invisible on \(shape)")
        }
    }

    @Test(arguments: CharacterCatalog.bundled.bodyShapes)
    func legacyPixelAccessoriesAreAttachedAndUnclipped(shape: BodyShape) {
        let ids = ["acc.leaf", "acc.bow", "acc.hat.cap", "acc.hat.crown", "acc.glasses"]
        var checked = 0
        for bits in 0..<(1 << ids.count) {
            var a = CharacterAppearance.default
            a.bodyShape = shape
            a.accessoryIDs = ids.indices.filter { bits & (1 << $0) != 0 }.map { ids[$0] }
            guard catalog.corrected(a).notes.isEmpty else { continue }   // invalid sets are blocked, not drawn
            checked += 1
            let layers = library.layers(for: a, expression: .idle, pose: .rest)
            let body = mask(layers.first { $0.kind == .body }!.indices)
            for layer in layers where layer.kind == .accessory {
                let on = layer.indices.indices.filter { layer.indices[$0] != 0 }
                #expect(!on.isEmpty, "\(layer.id) drew nothing on \(shape)")
                #expect(on.contains { near(body, $0 % n, $0 / n, 1) }, "\(layer.id) floats away from the \(shape) body")
                #expect(!on.contains { $0 % n == 0 || $0 % n == n - 1 || $0 / n == 0 || $0 / n == n - 1 },
                        "\(layer.id) touches the canvas edge on \(shape), so it may be clipped")
            }
        }
        #expect(checked > 1)
    }
}

struct CodecTests {
    @Test func schemaRoundTrip() throws {
        #expect(try AppearanceCodec.decode(AppearanceCodec.encode(.default)) == .default)
    }

    @Test func version1AppearancesLoadUnchanged() throws {
        let v1 = #"{"accessoryIDs":["acc.leaf"],"bodyShape":"cat","eyesID":"eyes.dot","idleSpeed":1,"idleStyle":"bounce","markingsID":"markings.belly","mouthID":"mouth.default","paletteID":"palette.mint","schemaVersion":1}"#
        let a = try AppearanceCodec.decode(Data(v1.utf8))
        #expect(a.bodyShape == .cat && a.schemaVersion == 1)
        let fixed = catalog.corrected(a).appearance
        #expect(fixed.schemaVersion == 2 && fixed.bodyShape == .cat)
        // It draws exactly as before: same body, same parts (the leaf doesn't fit the cat either way).
        var expected = a; expected.schemaVersion = 2; expected.accessoryIDs = []
        #expect(fixed == expected)
    }

    @Test func unknownBodiesAreReplaced() {
        var a = CharacterAppearance.default; a.bodyShape = "unicorn"
        let (fixed, notes) = catalog.corrected(a)
        #expect(fixed.bodyShape == catalog.bodyShapes[0] && notes.first?.contains("unicorn") == true)
    }

    @Test func exportReimportsIdentically() throws {
        var rng = SeededGenerator(seed: 7)
        for _ in 0..<100 {
            let a = catalog.randomAppearance(using: &rng)
            let data = try AppearanceCodec.encode(a)
            #expect(try AppearanceCodec.decode(data) == a)
            #expect(try AppearanceCodec.encode(AppearanceCodec.decode(data)) == data)   // byte-identical
        }
    }

    @Test func futureSchemaGivesAClearError() throws {
        var future = CharacterAppearance.default; future.schemaVersion = 99
        let data = try AppearanceCodec.encode(future)
        #expect(throws: AppearanceCodingError.unsupportedSchema(99)) { try AppearanceCodec.decode(data) }
        #expect(AppearanceCodingError.unsupportedSchema(99).errorDescription?.contains("newer version") == true)
        // A future file may also have fields this version doesn't know; it must still get the version message.
        let reshaped = Data(#"{"schemaVersion": 3, "body": {"kind": "dragon"}}"#.utf8)
        #expect(throws: AppearanceCodingError.unsupportedSchema(3)) { try AppearanceCodec.decode(reshaped) }
    }

    @Test func garbageIsRejected() {
        #expect(throws: AppearanceCodingError.unreadable) { try AppearanceCodec.decode(Data("hello".utf8)) }
        #expect(throws: AppearanceCodingError.unreadable) { try AppearanceCodec.decode(Data(#"{"schemaVersion": 1}"#.utf8)) }
    }
}

@MainActor
struct BodyExpansionTests {
    @Test func bodiesAreGroupedInManifestOrder() {
        #expect(catalog.bodyGroups.map(\.name) == ["Blobs", "Animals", "Creatures"])
        #expect(catalog.bodyGroups.first { $0.name == "Creatures" }?.bodies == [.dino])
        #expect(catalog.body(.dino).name == "Dinosaur" && catalog.body(.dino).idle == .stomp)
    }

    @Test func everyBodyLooksDifferent() {
        let r = CharacterRenderer()
        var prints = Set<UInt64>()
        for b in catalog.bodyShapes {
            var a = CharacterAppearance.default; a.bodyShape = b; a.accessoryIDs = []
            prints.insert(r.bitmap(for: a, expression: .idle, pose: .rest).fingerprint)
        }
        #expect(prints.count == catalog.bodyShapes.count)
    }

    @Test(arguments: [BodyShape.dino, .axolotl, .fox, .penguin, .frog])
    func animatedBodiesChangeBetweenFrames(body: BodyShape) {
        let r = CharacterRenderer()
        var a = CharacterAppearance.default; a.bodyShape = body; a.accessoryIDs = []
        var f1 = CharacterPose.rest; f1.frame = 1
        #expect(r.bitmap(for: a, expression: .idle, pose: .rest) != r.bitmap(for: a, expression: .idle, pose: f1))
    }

    @Test func idleProfilesMoveDifferently() {
        func motion(_ p: CharacterCatalog.IdleProfile) -> [Int] {
            let anim = CharacterAnimator(style: .bounce, speed: 1, profile: p)
            return stride(from: 0.0, to: 2.0, by: 0.05).map { t in
                let pose = anim.pose(at: t, expression: .idle, reduceMotion: false)
                return pose.bounce * 10 + pose.sway
            }
        }
        #expect(motion(.stomp).contains(10) && !motion(.stomp).contains(-10))          // steps down
        #expect(motion(.hop).contains(-30))                                            // jumps 3 pixels
        #expect(motion(.waddle).contains(-1) && motion(.waddle).contains(1))           // sways side to side
        let still = CharacterAnimator(style: .bounce, speed: 1, profile: .waddle).pose(at: 0.3, expression: .idle, reduceMotion: true)
        #expect(still.sway == 0 && still.bounce == 0 && still.frame == 0)              // Reduce Motion
    }

    /// A new body needs only a manifest entry and art; no code change.
    @Test func aManifestOnlyBodyWorksEndToEnd() throws {
        // A star-ish body drawn in the key greys, saved as body_star.png.
        let n = CharacterCanvas.size
        var rgba = [UInt8](repeating: 0, count: n * n * 4)
        func inside(_ x: Int, _ y: Int) -> Bool { let dx = Double(x - 32), dy = Double(y - 42); return dx * dx / 256 + dy * dy / 196 <= 1 }
        for y in 0..<n { for x in 0..<n where inside(x, y) {
            let edge = !inside(x - 1, y) || !inside(x + 1, y) || !inside(x, y - 1) || !inside(x, y + 1)
            let grey: UInt8 = edge ? 0x20 : 0x80
            let i = (y * n + x) * 4; rgba[i] = grey; rgba[i + 1] = grey; rgba[i + 2] = grey; rgba[i + 3] = 255
        } }
        let ctx = CGContext(data: &rgba, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let dir = FileManager.default.temporaryDirectory.appending(path: "star-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = CGImageDestinationCreateWithURL(dir.appending(path: "body_star.png") as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        #expect(CGImageDestinationFinalize(dest))

        var manifest = try String(contentsOf: CharacterCatalog.bundledResources!.appending(path: "manifest.json"), encoding: .utf8)
        manifest = manifest.replacingOccurrences(of: #"  "bodies": ["#, with: #"  "bodies": [ { "id": "body.star", "name": "Star", "group": "Creatures", "file": "body_star", "anchors": { "face": [32, 42], "top": [32, 29] } },"#)
        let c = CharacterCatalog.load(manifestData: Data(manifest.utf8), artDirectory: dir)
        #expect(c.issues == [])
        #expect(c.bodyShapes.first == "star" && c.body("star").name == "Star")

        var a = CharacterAppearance.default; a.bodyShape = "star"; a.accessoryIDs = ["acc.bow", "acc.glasses"]
        #expect(c.corrected(a).notes.isEmpty)
        let lib = CatalogSpriteLibrary(catalog: c)
        let layers = lib.layers(for: a, expression: .idle, pose: .rest)
        let body = layers.first { $0.kind == .body }!.indices.map { $0 != 0 }
        for l in layers where l.kind == .eyes || l.kind == .mouth {
            #expect(!l.indices.indices.contains { l.indices[$0] != 0 && !body[$0] }, "\(l.id) off the star")
        }
        // Without art or a built-in placeholder, the body is refused with a clear issue.
        let noArt = CharacterCatalog.load(manifestData: Data(manifest.utf8), artDirectory: nil)
        #expect(noArt.issues.contains { $0.contains("body.star has no art file and no built-in placeholder") })
        #expect(!noArt.bodyShapes.contains("star"))
    }
}

@MainActor
struct ArtPipelineTests {
    /// Writes a 64x64 PNG; `paint` returns RGBA for each pixel (nil = transparent).
    private func png(size: Int = 64, _ paint: (Int, Int) -> (UInt8, UInt8, UInt8, UInt8)?) throws -> URL {
        var bytes = [UInt8](repeating: 0, count: size * size * 4)
        for y in 0..<size { for x in 0..<size {
            if let (r, g, b, a) = paint(x, y) {
                let i = (y * size + x) * 4
                let f = Double(a) / 255   // premultiplied
                bytes[i] = UInt8(Double(r) * f); bytes[i + 1] = UInt8(Double(g) * f); bytes[i + 2] = UInt8(Double(b) * f); bytes[i + 3] = a
            }
        } }
        let ctx = CGContext(data: &bytes, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let image = ctx.makeImage()!
        let url = FileManager.default.temporaryDirectory.appending(path: "milo-art-\(UUID().uuidString)").appending(path: "x.png")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        #expect(CGImageDestinationFinalize(dest))
        return url
    }

    @Test func keyGreysMapToSlotsTheRightWayUp() throws {
        let url = try png { x, y in
            if x == 1 && y == 2 { return (0x20, 0x20, 0x20, 255) }   // outline, near the top
            if x == 60 && y == 61 { return (0xE0, 0xE0, 0xE0, 255) } // accent, near the bottom
            return nil
        }
        let px = try SpriteArt.decode(url: url)
        #expect(px[2 * n + 1] == PaletteSlot.outline.rawValue)
        #expect(px[61 * n + 60] == PaletteSlot.accent.rawValue)
        #expect(px.filter { $0 != 0 }.count == 2)
    }

    @Test func softEdgesWrongSizesAndStrayColoursAreRejected() throws {
        let soft = try png { x, y in x == 5 && y == 5 ? (0x80, 0x80, 0x80, 128) : nil }
        #expect(throws: SpriteArt.DecodeError.self) { try SpriteArt.decode(url: soft) }
        let stray = try png { x, y in x == 5 && y == 5 ? (0xFF, 0x00, 0x00, 255) : nil }
        #expect(throws: SpriteArt.DecodeError.self) { try SpriteArt.decode(url: stray) }
        let big = try png(size: 128) { _, _ in nil }
        #expect(throws: SpriteArt.DecodeError.self) { try SpriteArt.decode(url: big) }
    }

    @Test func drawnArtReplacesThePlaceholder() throws {
        // A one-pixel "body" at (10, 50), drawn in the base grey.
        let src = try png { x, y in x == 10 && y == 50 ? (0x80, 0x80, 0x80, 255) : nil }
        let dir = src.deletingLastPathComponent()
        try FileManager.default.moveItem(at: src, to: dir.appending(path: "body_blob.png"))
        let data = try Data(contentsOf: CharacterCatalog.bundledResources!.appending(path: "manifest.json"))
        var manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var bodies = try #require(manifest["bodies"] as? [[String: Any]])
        let index = try #require(bodies.firstIndex { $0["id"] as? String == "body.blob" })
        bodies[index]["file"] = "body_blob"; manifest["bodies"] = bodies
        let c = CharacterCatalog.load(manifestData: try JSONSerialization.data(withJSONObject: manifest), artDirectory: dir)
        #expect(c.issues == [])
        var a = CharacterAppearance.default; a.accessoryIDs = []; a.markingsID = "markings.none"
        let bmp = CharacterRenderer(catalog: c).bitmap(for: a, expression: .idle, pose: .rest)
        #expect(bmp.pixels[50 * n + 10] == c.palette(id: a.paletteID).colour(for: .base))
        #expect(bmp.pixels[50 * n + 32] == .clear)   // no placeholder body underneath
    }

    @Test func missingArtIsReportedButNotFatal() {
        let (_, issues) = SpriteArt.load(directory: nil, referenced: ["eyes_round"])
        #expect(issues.first?.contains("placeholders") == true)
    }
}

/// Deterministic RNG so random tests are repeatable.
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

@MainActor
struct ThreeDimensionalCharacterTests {
    @Test(arguments: CharacterCatalog.bundled.bodyShapes)
    func savedBodiesHaveGeometryAndAFace(shape: BodyShape) throws {
        var appearance = CharacterAppearance.default
        appearance.bodyShape = shape
        let scene = CharacterScene.make(appearance: appearance, animated: false)
        let character = try #require(scene.rootNode.childNode(withName: "character", recursively: false))
        #expect(character.childNodes.contains { $0.geometry != nil })
        #expect(character.childNode(withName: "face", recursively: false) != nil)
        #expect(!character.hasActions)
    }

    @Test(arguments: CharacterExpression.allCases)
    func reducedMotionDisablesAllActions(expression: CharacterExpression) {
        let scene = CharacterScene.make(appearance: .default, expression: expression, animated: false)
        scene.rootNode.enumerateChildNodes { node, _ in
            #expect(!node.hasActions)
        }
    }
}
