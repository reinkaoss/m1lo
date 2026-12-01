import CoreGraphics
import Foundation
import ImageIO

/// Hand-drawn sprite layers loaded from 1x PNGs.
///
/// Art is drawn in five key greys, which map to palette slots so any palette can recolour it:
/// `#202020` outline, `#505050` shadow, `#808080` base, `#B0B0B0` highlight, `#E0E0E0` accent.
/// Alpha must be fully on or fully off. Files are `<base>.png` or `<base>_<state>.png`,
/// where `<base>` is the `file` value in the manifest and `<state>` is an expression name,
/// `blink` (eyes closed) or `talk1` (second talking mouth frame).
struct SpriteArt: Sendable {
    static let keyGreys: [(grey: UInt8, slot: PaletteSlot)] = [
        (0x20, .outline), (0x50, .shadow), (0x80, .base), (0xB0, .highlight), (0xE0, .accent),
    ]
    /// Tolerance per channel, to survive colour-profile rounding in export tools.
    static let tolerance = 3

    private(set) var layers: [String: [UInt8]] = [:]

    /// Most specific match first: `<base>_<state>`, then `<base>`.
    func indices(base: String?, state: String? = nil) -> [UInt8]? {
        guard let base else { return nil }
        if let state, let hit = layers["\(base)_\(state)"] { return hit }
        return layers[base]
    }

    static func load(directory: URL?, referenced: Set<String>) -> (SpriteArt, [String]) {
        var art = SpriteArt()
        var issues: [String] = []
        guard let directory,
              let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        else {
            if !referenced.isEmpty { issues.append("Sprite folder missing; using placeholders for \(referenced.sorted().joined(separator: ", "))") }
            return (art, issues)
        }
        for url in urls where url.pathExtension.lowercased() == "png" {
            let name = url.deletingPathExtension().lastPathComponent
            let base = referenced.first { name == $0 || name.hasPrefix($0 + "_") }
            guard base != nil else { issues.append("\(url.lastPathComponent) isn't referenced by the manifest"); continue }
            do { art.layers[name] = try decode(url: url) } catch { issues.append("\(url.lastPathComponent): \(error)") }
        }
        for base in referenced.sorted() where !art.layers.keys.contains(where: { $0 == base || $0.hasPrefix(base + "_") }) {
            issues.append("No PNG for \(base); using placeholder")
        }
        return (art, issues)
    }

    struct DecodeError: Error, CustomStringConvertible {
        let description: String
    }

    static func decode(url: URL) throws -> [UInt8] {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw DecodeError(description: "not a readable PNG") }
        return try decode(image: image)
    }

    static func decode(image: CGImage) throws -> [UInt8] {
        let n = CharacterCanvas.size
        guard image.width == n, image.height == n else {
            throw DecodeError(description: "is \(image.width)x\(image.height), must be \(n)x\(n) at 1x")
        }
        var rgba = [UInt8](repeating: 0, count: n * n * 4)
        let ok = rgba.withUnsafeMutableBytes { buf -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(data: buf.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .none
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
            return true
        }
        guard ok else { throw DecodeError(description: "could not be drawn") }

        var out = [UInt8](repeating: 0, count: n * n)
        for i in 0..<(n * n) {
            let r = rgba[i * 4], g = rgba[i * 4 + 1], b = rgba[i * 4 + 2], a = rgba[i * 4 + 3]
            let x = i % n, y = i / n
            if a == 0 { continue }
            guard a == 255 else { throw DecodeError(description: "semi-transparent pixel at \(x),\(y); use hard alpha only") }
            guard let slot = keyGreys.first(where: { abs(Int($0.grey) - Int(r)) <= tolerance && abs(Int($0.grey) - Int(g)) <= tolerance && abs(Int($0.grey) - Int(b)) <= tolerance })?.slot else {
                throw DecodeError(description: String(format: "off-palette colour #%02X%02X%02X at %d,%d; use the five key greys", r, g, b, x, y))
            }
            out[i] = slot.rawValue
        }
        return out
    }
}
