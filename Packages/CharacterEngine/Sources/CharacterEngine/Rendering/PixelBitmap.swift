import CoreGraphics
import Foundation
import SwiftUI

public struct RGBA: Hashable, Sendable {
    public var r: UInt8, g: UInt8, b: UInt8, a: UInt8
    public static let clear = RGBA(r: 0, g: 0, b: 0, a: 0)
    public init(r: UInt8, g: UInt8, b: UInt8, a: UInt8 = 255) { self.r = r; self.g = g; self.b = b; self.a = a }
    public init(hex: UInt32) { self.init(r: UInt8((hex >> 16) & 0xFF), g: UInt8((hex >> 8) & 0xFF), b: UInt8(hex & 0xFF)) }
    /// Parses `#RRGGBB` or `RRGGBB`.
    public init?(hexString s: String) {
        let t = s.hasPrefix("#") ? String(s.dropFirst()) : s
        guard t.count == 6, let v = UInt32(t, radix: 16) else { return nil }
        self.init(hex: v)
    }
    public var color: Color { Color(.sRGB, red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255, opacity: Double(a) / 255) }
}

public enum PaletteSlot: UInt8, Sendable, CaseIterable { case transparent = 0, outline, shadow, base, highlight, accent }

public struct Palette: Hashable, Sendable, Identifiable {
    public let id: String
    public let name: String
    let colours: [RGBA]   // indexed by PaletteSlot.rawValue

    init(_ id: String, _ hex: UInt32...) {
        self.id = id; name = Palette.defaultName(id); colours = [.clear] + hex.map { RGBA(hex: $0) }
    }
    init(id: String, name: String?, outline: RGBA, shadow: RGBA, base: RGBA, highlight: RGBA, accent: RGBA) {
        self.id = id; self.name = name ?? Palette.defaultName(id)
        colours = [.clear, outline, shadow, base, highlight, accent]
    }
    public func colour(for slot: PaletteSlot) -> RGBA { colours[Int(slot.rawValue)] }
    static func defaultName(_ id: String) -> String { (id.split(separator: ".").last.map(String.init) ?? id).capitalized }
}

/// Fixed palettes for parts that never take the character's colours.
enum FixedPalettes {
    static let features = Palette("palette.features", 0x1B1B2F, 0x5A3A4A, 0xF28CA0, 0xFFFFFF, 0xFFD166)
    static let leaf = Palette("palette.leaf", 0x1E3D1E, 0x3F7A34, 0x6FBF4A, 0xB5E58C, 0x6FBF4A)
    static let cap = Palette("palette.cap", 0x3A1418, 0x9C2A33, 0xD94452, 0xF28C8C, 0xFFFFFF)
    static let gold = Palette("palette.gold", 0x5C3D0A, 0xC98A1A, 0xF2C14E, 0xFFF0B3, 0xE5484D)
    static let glasses = Palette("palette.glasses", 0x1B1B2F, 0x3A3A55, 0x6A6A8A, 0xCDE8FF, 0x1B1B2F)
}

public enum LayerKind: Int, Sendable, Comparable {
    case body = 0, markings, eyes, mouth, accessory, effect
    public static func < (l: LayerKind, r: LayerKind) -> Bool { l.rawValue < r.rawValue }
}

enum PaletteSource: Hashable, Sendable { case character, fixed(Palette) }

/// One full-canvas indexed layer (row-major PaletteSlot raw values).
struct SpriteLayer: Hashable, Sendable {
    let id: String
    let kind: LayerKind
    let indices: [UInt8]
    let paletteSource: PaletteSource
    var clipsToBody = false
}

public struct PixelBitmap: Equatable, Sendable {
    public let width: Int, height: Int
    public var pixels: [RGBA]
    public init(width: Int, height: Int) {
        self.width = width; self.height = height
        pixels = Array(repeating: .clear, count: width * height)
    }

    /// 1 image pixel per sprite pixel, never interpolated. Alpha is 0 or 255.
    public func makeCGImage() -> CGImage? {
        var bytes = [UInt8](); bytes.reserveCapacity(pixels.count * 4)
        for p in pixels {
            if p.a == 0 { bytes += [0, 0, 0, 0] } else { bytes += [p.r, p.g, p.b, 255] }
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// Stable FNV-1a hash for golden tests.
    public var fingerprint: UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for p in pixels { for b in [p.r, p.g, p.b, p.a] { h = (h ^ UInt64(b)) &* 0x100000001b3 } }
        return h
    }
}
