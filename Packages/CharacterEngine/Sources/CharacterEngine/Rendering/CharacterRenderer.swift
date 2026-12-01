import CoreGraphics
import Foundation

@MainActor
public final class CharacterRenderer {
    private struct Key: Hashable {
        let appearance: CharacterAppearance, expression: CharacterExpression, pose: CharacterPose
    }
    /// One renderer for the app, so every view shares the bitmap cache.
    public static let shared = CharacterRenderer()

    public let catalog: CharacterCatalog
    private let library: any SpriteProviding
    private var cache: [Key: CGImage] = [:]
    private static let cacheLimit = 256   // 64x64x4 bytes each, so about 4 MB at most

    public convenience init(catalog: CharacterCatalog = .bundled) {
        self.init(catalog: catalog, library: CatalogSpriteLibrary(catalog: catalog))
    }

    init(catalog: CharacterCatalog, library: any SpriteProviding) {
        self.catalog = catalog
        self.library = library
    }

    func image(for a: CharacterAppearance, expression e: CharacterExpression, pose: CharacterPose) -> CGImage? {
        var p = pose; p.bounce = 0; p.sway = 0   // offsets are applied by the view, not baked into bitmaps
        let key = Key(appearance: a, expression: e, pose: p)
        if let hit = cache[key] { return hit }
        guard let img = bitmap(for: a, expression: e, pose: p).makeCGImage() else { return nil }
        if cache.count >= Self.cacheLimit { cache.removeAll(keepingCapacity: true) }
        cache[key] = img
        return img
    }

    /// A still frame, for thumbnails and exports.
    public func stillImage(for a: CharacterAppearance, expression e: CharacterExpression = .idle) -> CGImage? {
        image(for: a, expression: e, pose: .rest)
    }

    func bitmap(for a: CharacterAppearance, expression e: CharacterExpression, pose: CharacterPose) -> PixelBitmap {
        Self.composite(library.layers(for: a, expression: e, pose: pose), palette: catalog.palette(id: a.paletteID))
    }

    /// Paints layers in order with hard alpha. Pure and deterministic.
    nonisolated static func composite(_ layers: [SpriteLayer], palette: Palette) -> PixelBitmap {
        let n = CharacterCanvas.size
        var bmp = PixelBitmap(width: n, height: n)
        var bodyMask: [Bool]?
        // Stable sort keeps accessory order as chosen.
        let ordered = layers.enumerated().sorted { ($0.element.kind, $0.offset) < ($1.element.kind, $1.offset) }.map(\.element)
        for layer in ordered {
            precondition(layer.indices.count == n * n, "Layer \(layer.id) is not \(n)x\(n)")
            let pal: Palette
            switch layer.paletteSource {
            case .character: pal = palette
            case .fixed(let f): pal = f
            }
            for i in layer.indices.indices {
                guard let slot = PaletteSlot(rawValue: layer.indices[i]), slot != .transparent else { continue }
                if layer.clipsToBody, let m = bodyMask, !m[i] { continue }
                bmp.pixels[i] = pal.colour(for: slot)
            }
            if layer.kind == .body { bodyMask = layer.indices.map { $0 != 0 } }
        }
        return bmp
    }
}

/// Integer device-pixel scaling: every sprite pixel is the same size on screen.
public struct PixelLayout: Equatable, Sendable {
    public let pixelScale: Int, pixelPoints: CGFloat, sidePoints: CGFloat
    public init(canvas: Int, available: CGSize, displayScale: CGFloat, fill: CGFloat = 0.9) {
        let px = min(available.width, available.height) * fill * displayScale
        pixelScale = max(1, Int(px) / canvas)
        pixelPoints = CGFloat(pixelScale) / displayScale
        sidePoints = CGFloat(canvas) * pixelPoints
    }
}
