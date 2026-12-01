import Foundation
import PDFKit
import UIKit
import Vision

/// Pulls text out of documents, page by page, entirely on device.
enum DocumentText {
    enum Kind: String, Codable, Sendable {
        case pdf, text, markdown, image, epub
        var label: String {
            switch self {
            case .pdf: "PDF"
            case .text: "Text"
            case .markdown: "Markdown"
            case .image: "Image"
            case .epub: "Book"
            }
        }
        static func from(fileExtension ext: String) -> Kind? {
            switch ext.lowercased() {
            case "pdf": .pdf
            case "epub": .epub
            case "txt", "text": .text
            case "md", "markdown": .markdown
            case "png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "gif", "webp": .image
            default: nil
            }
        }
    }

    struct Page: Sendable { var number: Int?; var text: String }

    enum Failure: Error, LocalizedError {
        case unreadable, empty
        var errorDescription: String? {
            switch self {
            case .unreadable: "This file couldn't be opened. It may be damaged or password-protected."
            case .empty: "No text was found in this file."
            }
        }
    }

    static func pageCount(_ url: URL, kind: Kind) -> Int {
        switch kind {
        case .pdf: PDFDocument(url: url)?.pageCount ?? 0
        case .epub: max(EPUB.chapterCount(of: url), 1)
        default: 1
        }
    }

    /// Calls `page` for each page's text, in order. Scanned PDF pages and images go through OCR.
    static func extract(_ url: URL, kind: Kind, page handle: (Page) throws -> Void) throws {
        switch kind {
        case .text, .markdown:
            guard let data = try? Data(contentsOf: url) else { throw Failure.unreadable }
            let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
            try handle(Page(number: nil, text: text))
        case .epub:
            var number = 0
            try EPUB.chapters(of: url) { text in
                try Task.checkCancellation()
                number += 1
                try handle(Page(number: number, text: text))
            }
        case .image:
            guard let image = UIImage(contentsOfFile: url.path)?.cgImage else { throw Failure.unreadable }
            try handle(Page(number: nil, text: try ocr(image)))
        case .pdf:
            guard let pdf = PDFDocument(url: url), !pdf.isLocked else { throw Failure.unreadable }
            for i in 0..<pdf.pageCount {
                try Task.checkCancellation()
                try autoreleasepool {   // keeps memory flat on long PDFs
                    guard let p = pdf.page(at: i) else { return }
                    var text = p.string ?? ""
                    if text.trimmingCharacters(in: .whitespacesAndNewlines).count < 20, let image = render(p) {
                        text = (try? ocr(image)) ?? text   // probably a scanned page
                    }
                    try handle(Page(number: i + 1, text: text))
                }
            }
        }
    }

    private static func render(_ page: PDFPage) -> CGImage? {
        let bounds = page.bounds(for: .mediaBox)
        let scale = min(2, 2000 / max(bounds.width, bounds.height, 1))
        let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        let image = UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor.white.setFill(); ctx.fill(CGRect(origin: .zero, size: size))
            ctx.cgContext.translateBy(x: 0, y: size.height)
            ctx.cgContext.scaleBy(x: scale, y: -scale)
            page.draw(with: .mediaBox, to: ctx.cgContext)
        }
        return image.cgImage
    }

    /// Apple's on-device text recognition. No network.
    static func ocr(_ image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["en-GB", "en-US"]
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}

/// Splits text into overlapping passages of roughly `target` characters, breaking at paragraphs or sentences.
enum Chunker {
    static let target = 1_400      // about 350 to 450 tokens
    static let overlap = 200

    static func chunks(_ text: String, target: Int = target, overlap: Int = overlap) -> [String] {
        let clean = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return [] }
        guard clean.count > target else { return [clean] }

        // Sentence-ish pieces, so chunks never cut mid-sentence (unless a sentence is enormous).
        var pieces: [String] = []
        clean.enumerateSubstrings(in: clean.startIndex..., options: [.bySentences, .localized]) { s, _, _, _ in
            if let s, !s.isEmpty { pieces.append(s) }
        }
        if pieces.isEmpty { pieces = [clean] }
        pieces = pieces.flatMap { p in
            p.count <= target ? [p] : stride(from: 0, to: p.count, by: target).map { i in
                String(p.dropFirst(i).prefix(target))
            }
        }

        var out: [String] = []
        var current = ""
        for p in pieces {
            if current.count + p.count > target, !current.isEmpty {
                out.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
                // Carry the tail over so a fact split across the boundary is still findable.
                let tail = String(current.suffix(overlap))
                current = (tail.firstIndex(of: " ").map { String(tail[$0...]) } ?? tail)
            }
            current += p
        }
        if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            out.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return out
    }
}
