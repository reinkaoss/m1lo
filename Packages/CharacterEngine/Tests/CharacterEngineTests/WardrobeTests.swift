import Foundation
import SceneKit
import Testing
@testable import CharacterEngine
#if canImport(AppKit)
import AppKit
#endif

@MainActor
struct WardrobeTests {
    @Test func completeLooksAreValidAndRoundTrip() throws {
        for look in CharacterLook.all {
            #expect(CharacterCatalog.bundled.corrected(look.appearance).notes.isEmpty, "Invalid look: \(look.name)")
            #expect(try AppearanceCodec.decode(AppearanceCodec.encode(look.appearance)) == look.appearance)
        }
    }

    @Test func everyPieceHasOneCategoryAndRealGeometryOnEverySupportedBody() throws {
        let catalog = CharacterCatalog.bundled
        for part in catalog.parts(.accessory) {
            #expect(WardrobeCategory.allCases.filter { $0.contains(part.id) }.count == 1, "Missing category: \(part.id)")
            for body in catalog.bodyShapes where catalog.fits(part.id, body: body) {
                var appearance = CharacterAppearance.default
                appearance.bodyShape = body; appearance.accessoryIDs = [part.id]
                let scene = CharacterScene.make(appearance: appearance, animated: false)
                let piece = try #require(scene.rootNode.childNode(withName: part.id, recursively: true))
                #expect(!piece.childNodes.isEmpty, "Invisible piece: \(part.id)")
                let bounds = piece.boundingBox
                #expect(bounds.min.x.isFinite && bounds.max.y.isFinite && bounds.max.z.isFinite)
                #expect(bounds.max.x > bounds.min.x && bounds.max.y > bounds.min.y)
            }
        }
    }

    @Test func wardrobeSlotsExcludeEachOtherInBothDirections() {
        let catalog = CharacterCatalog.bundled
        for category in WardrobeCategory.allCases {
            let pieces = catalog.parts(.accessory).filter { category.contains($0.id) }
            for a in pieces { for b in pieces where a.id != b.id {
                #expect(catalog.conflicts(a.id,b.id), "Overlapping slot: \(a.id) and \(b.id)")
                #expect(catalog.conflicts(b.id,a.id))
            }}
        }
    }

    @Test func missingOptionalStyleFieldsStillLoad() throws {
        let old = #"{"schemaVersion":2,"bodyShape":"blob","paletteID":"palette.mint","eyesID":"eyes.dot","mouthID":"mouth.default","markingsID":"markings.belly","accessoryIDs":["acc.leaf"],"idleStyle":"bounce","idleSpeed":1}"#
        let a = try AppearanceCodec.decode(Data(old.utf8))
        #expect(a.outfitPaletteID == nil && a.finish == nil)
        #expect(CharacterCatalog.bundled.corrected(a).notes.isEmpty)
    }

    @Test func creaturesHaveDistinctCoreMeshesAndClothesStayBelowTheirFaces() throws {
        var meshes = Set<Data>()
        for body in CharacterCatalog.bundled.bodyShapes {
            var a = CharacterAppearance.default
            a.bodyShape = body; a.accessoryIDs = ["acc.clothes.sweater"]
            let scene = CharacterScene.make(appearance: a, animated: false)
            let character = try #require(scene.rootNode.childNode(withName: "character", recursively: false))
            let mesh = try #require(character.childNode(withName: "sculpted-body", recursively: false)?.geometry?.sources(for: .vertex).first)
            #expect(meshes.insert(mesh.data).inserted, "Shared core mesh: \(body)")
            let face = try #require(character.childNode(withName: "face", recursively: false))
            let garment = try #require(character.childNode(withName: "garment", recursively: true))
            let source = try #require(garment.geometry?.sources(for: .vertex).first)
            // Only indexed triangles are visible; unreferenced vertices above the neckline are harmless.
            let element = try #require(garment.geometry?.elements.first)
            let indices: [Int32] = element.data.withUnsafeBytes { bytes in
                (0..<(element.primitiveCount*3)).map { bytes.loadUnaligned(fromByteOffset: $0*4,as: Int32.self) }
            }
            let vertices = CharacterBody.coordinates(source)
            let highest = indices.map { garment.convertPosition(vertices[Int($0)], to: character).y }.max() ?? 0
            #expect(highest < face.position.y - 0.26, "Clothes cover \(body)'s mouth")
        }
    }

    #if canImport(AppKit)
    /// Optional visual QA output; ordinary test runs do not write files.
    @Test func renderLookbookForReview() throws {
        guard let path = ProcessInfo.processInfo.environment["MILO_LOOKBOOK_DIRECTORY"] else { return }
        let folder = URL(filePath: path)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var appearances = CharacterLook.all.map { ($0.id, $0.appearance) }
        appearances += CharacterCatalog.bundled.bodyShapes.map { body in
            var a = CharacterAppearance.default
            a.bodyShape = body; a.paletteID = "palette.vanilla"; a.accessoryIDs = []; a.markingsID = "markings.none"
            return ("body-"+body.rawValue,a)
        }
        for (id, appearance) in appearances {
            let renderer = SCNRenderer(device: nil, options: nil)
            renderer.scene = CharacterScene.make(appearance: appearance, animated: false)
            let image = renderer.snapshot(atTime: 0, with: CGSize(width: 480,height: 480), antialiasingMode: .multisampling4X)
            let data = try #require(image.tiffRepresentation)
            let bitmap = try #require(NSBitmapImageRep(data: data))
            try #require(bitmap.representation(using: .png, properties: [:])).write(to: folder.appending(path: id+".png"))
        }
    }
    #endif
}
