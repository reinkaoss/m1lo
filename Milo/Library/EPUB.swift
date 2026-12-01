import Compression
import Foundation

/// Reads files out of a zip archive (stored or deflated entries; no Zip64, no encryption). Enough for EPUB.
struct ZipArchive {
    struct Entry { var method: UInt16; var compressedSize: Int; var size: Int; var headerOffset: Int }

    private let data: Data
    private(set) var entries: [String: Entry] = [:]

    init?(url: URL) {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count > 22 else { return nil }
        self.data = data
        // The end-of-central-directory record is at the very end, after an optional comment.
        var eocd = data.count - 22
        let floor = max(0, data.count - 22 - 65_535)
        while eocd >= floor, u32(eocd) != 0x0605_4b50 { eocd -= 1 }
        guard eocd >= floor else { return nil }
        let count = Int(u16(eocd + 10))
        var p = Int(u32(eocd + 16))
        for _ in 0..<count {
            guard p + 46 <= data.count, u32(p) == 0x0201_4b50 else { return nil }
            let nameLength = Int(u16(p + 28)), extra = Int(u16(p + 30)), comment = Int(u16(p + 32))
            guard p + 46 + nameLength <= data.count else { return nil }
            let name = String(decoding: data.subdata(in: p + 46..<p + 46 + nameLength), as: UTF8.self)
            entries[name] = Entry(method: u16(p + 10), compressedSize: Int(u32(p + 20)), size: Int(u32(p + 24)), headerOffset: Int(u32(p + 42)))
            p += 46 + nameLength + extra + comment
        }
    }

    func contents(of name: String) -> Data? {
        guard let e = entries[name], e.headerOffset + 30 <= data.count, u32(e.headerOffset) == 0x0403_4b50 else { return nil }
        let start = e.headerOffset + 30 + Int(u16(e.headerOffset + 26)) + Int(u16(e.headerOffset + 28))
        guard start + e.compressedSize <= data.count, e.size <= 64 * 1_048_576 else { return nil }
        let raw = data.subdata(in: start..<start + e.compressedSize)
        switch e.method {
        case 0: return raw
        case 8:
            guard e.size > 0 else { return Data() }
            var out = Data(count: e.size)
            let written = out.withUnsafeMutableBytes { dst in
                raw.withUnsafeBytes { src in
                    compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, e.size,
                                              src.bindMemory(to: UInt8.self).baseAddress!, raw.count, nil, COMPRESSION_ZLIB)
                }
            }
            return written == e.size ? out : nil
        default: return nil
        }
    }

    private func u16(_ i: Int) -> UInt16 { UInt16(data[data.startIndex + i]) | UInt16(data[data.startIndex + i + 1]) << 8 }
    private func u32(_ i: Int) -> UInt32 { UInt32(u16(i)) | UInt32(u16(i + 2)) << 16 }
}

/// EPUB books: a zip of XHTML chapters with a reading order. Text only; pictures are skipped.
enum EPUB {
    struct Book { var title: String?; var chapterPaths: [String]; var zip: ZipArchive }

    static func open(_ url: URL) -> Book? {
        guard let zip = ZipArchive(url: url),
              let container = zip.contents(of: "META-INF/container.xml").map({ String(decoding: $0, as: UTF8.self) }),
              let opfPath = firstMatch(#"full-path\s*=\s*"([^"]+)""#, in: container),
              let opf = zip.contents(of: opfPath).map({ String(decoding: $0, as: UTF8.self) }) else { return nil }
        let base = opfPath.contains("/") ? String(opfPath[..<opfPath.lastIndex(of: "/")!]) + "/" : ""
        // Manifest: id → file. Spine: the reading order, by id.
        var files: [String: String] = [:]
        for item in allMatches(#"<item\b[^>]*>"#, in: opf) {
            if let id = firstMatch(#"\bid\s*=\s*"([^"]+)""#, in: item), let href = firstMatch(#"\bhref\s*=\s*"([^"]+)""#, in: item) {
                files[id] = href
            }
        }
        let paths = allMatches(#"<itemref\b[^>]*>"#, in: opf)
            .compactMap { firstMatch(#"\bidref\s*=\s*"([^"]+)""#, in: $0) }
            .compactMap { files[$0] }
            .map { base + ($0.removingPercentEncoding ?? $0).components(separatedBy: "#")[0] }
        let title = firstMatch(#"<dc:title[^>]*>([^<]+)</dc:title>"#, in: opf).map(decodeEntities)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Book(title: title?.isEmpty == false ? title : nil, chapterPaths: paths, zip: zip)
    }

    static func title(of url: URL) -> String? { open(url)?.title }
    static func chapterCount(of url: URL) -> Int { open(url)?.chapterPaths.count ?? 0 }

    /// Calls `handle` with each chapter's text, in reading order. Empty chapters (covers, blank pages) are skipped.
    static func chapters(of url: URL, _ handle: (String) throws -> Void) throws {
        guard let book = open(url) else { throw DocumentText.Failure.unreadable }
        for path in book.chapterPaths {
            guard let data = book.zip.contents(of: path) else { continue }
            let text = plainText(fromHTML: String(decoding: data, as: UTF8.self))
            if text.count >= 20 { try handle(text) }
        }
    }

    static func plainText(fromHTML html: String) -> String {
        var t = html
        t = t.replacingOccurrences(of: #"(?is)<(script|style|head)\b.*?</\1>"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?i)</(p|div|h[1-6]|li|tr|blockquote|section)>|<br\s*/?>"#, with: "\n\n", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?s)<[^>]+>"#, with: "", options: .regularExpression)
        t = decodeEntities(t)
        t = t.replacingOccurrences(of: #"[ \t\u{00A0}]+"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #" ?\n ?"#, with: "\n", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func decodeEntities(_ s: String) -> String {
        var t = s
        for (name, value) in ["&nbsp;": " ", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&apos;": "'", "&#39;": "'",
                              "&mdash;": "\u{2014}", "&ndash;": "\u{2013}", "&hellip;": "\u{2026}", "&rsquo;": "\u{2019}",
                              "&lsquo;": "\u{2018}", "&ldquo;": "\u{201C}", "&rdquo;": "\u{201D}"] {
            t = t.replacingOccurrences(of: name, with: value)
        }
        // Numeric entities: &#8217; and &#x2019;
        while let r = t.range(of: #"&#(x[0-9a-fA-F]+|\d+);"#, options: .regularExpression) {
            let body = t[r].dropFirst(2).dropLast()
            let code = body.hasPrefix("x") ? UInt32(body.dropFirst(), radix: 16) : UInt32(body)
            t.replaceSubrange(r, with: code.flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? "")
        }
        return t.replacingOccurrences(of: "&amp;", with: "&")
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        let range = m.numberOfRanges > 1 ? m.range(at: 1) : m.range
        return Range(range, in: text).map { String(text[$0]) }
    }

    private static func allMatches(_ pattern: String, in text: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text).map { String(text[$0]) } }
    }
}
