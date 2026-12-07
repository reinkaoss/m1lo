import SwiftUI

/// A reply's text split into the pieces Markdown describes. Parsing is forgiving, because a reply is shown
/// while it is still being written: an unclosed code block or a half-typed "**" simply shows as it is so far.
enum MarkdownBlock: Equatable {
    case paragraph(String)
    case heading(level: Int, String)
    case bullet(indent: Int, String)
    case numbered(indent: Int, marker: String, String)
    case quote(String)
    case code(language: String, String)
    case table(header: [String], rows: [[String]])
    case rule

    static func parse(_ text: String) -> [MarkdownBlock] {
        var out: [MarkdownBlock] = []
        var paragraph: [String] = []
        var quote: [String] = []
        func flush() {
            if !paragraph.isEmpty { out.append(.paragraph(paragraph.joined(separator: "\n"))); paragraph = [] }
            if !quote.isEmpty { out.append(.quote(quote.joined(separator: "\n"))); quote = [] }
        }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } / 2

            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flush()
                let fence = String(trimmed.prefix(3))
                let language = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var body: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) { body.append(lines[i]); i += 1 }
                out.append(.code(language: language, body.joined(separator: "\n")))
                i += 1   // the closing fence, if it has arrived yet
                continue
            }
            if trimmed.isEmpty { flush(); i += 1; continue }
            if trimmed.range(of: #"^(-{3,}|\*{3,}|_{3,})$"#, options: .regularExpression) != nil { flush(); out.append(.rule); i += 1; continue }
            if let r = trimmed.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
                flush()
                let level = trimmed[r].filter { $0 == "#" }.count
                out.append(.heading(level: level, String(trimmed[r.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "# "))))
                i += 1; continue
            }
            if trimmed.hasPrefix(">") {
                if !paragraph.isEmpty { flush() }
                quote.append(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces))
                i += 1; continue
            }
            // A table: a row of cells, then a row of dashes.
            if trimmed.hasPrefix("|"), i + 1 < lines.count,
               lines[i + 1].trimmingCharacters(in: .whitespaces).range(of: #"^\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)*\|?$"#, options: .regularExpression) != nil {
                flush()
                func cells(_ s: String) -> [String] {
                    var t = s.trimmingCharacters(in: .whitespaces)
                    if t.hasPrefix("|") { t.removeFirst() }
                    if t.hasSuffix("|") { t.removeLast() }
                    return t.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                }
                let header = cells(trimmed)
                var rows: [[String]] = []
                i += 2
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|") { rows.append(cells(lines[i])); i += 1 }
                out.append(.table(header: header, rows: rows))
                continue
            }
            if let r = trimmed.range(of: #"^[-*+\x{2022}]\s+"#, options: .regularExpression) {
                flush()
                out.append(.bullet(indent: indent, String(trimmed[r.upperBound...])))
                i += 1; continue
            }
            if let r = trimmed.range(of: #"^\d{1,3}[.)]\s+"#, options: .regularExpression) {
                flush()
                out.append(.numbered(indent: indent, marker: trimmed[r].trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ")", with: "."),
                                     String(trimmed[r.upperBound...])))
                i += 1; continue
            }
            if !quote.isEmpty { flush() }
            paragraph.append(trimmed)
            i += 1
        }
        flush()
        return out
    }
}

enum MarkdownInline {
    /// Bold, italic, strikethrough, `code` and links. Maths written as $…$ is turned into plain symbols first.
    static func attributed(_ text: String) -> AttributedString {
        let source = maths(text)
        guard var a = try? AttributedString(markdown: source, options: .init(allowsExtendedAttributes: false,
                                                                               interpretedSyntax: .inlineOnlyPreservingWhitespace,
                                                                               failurePolicy: .returnPartiallyParsedIfPossible)) else {
            return AttributedString(source)
        }
        for run in a.runs {
            if run.inlinePresentationIntent?.contains(.code) == true {
                a[run.range].font = .system(.callout, design: .monospaced)
                a[run.range].backgroundColor = Color.white.opacity(0.12)
            }
            if run.link != nil {
                a[run.range].underlineStyle = .single
            }
        }
        return a
    }

    private static let symbols: [(String, String)] = [
        ("\\times", "×"), ("\\cdot", "·"), ("\\div", "÷"), ("\\pm", "±"), ("\\leq", "≤"), ("\\geq", "≥"), ("\\neq", "≠"), ("\\approx", "≈"),
        ("\\infty", "∞"), ("\\pi", "π"), ("\\alpha", "α"), ("\\beta", "β"), ("\\gamma", "γ"), ("\\delta", "δ"), ("\\Delta", "Δ"), ("\\theta", "θ"),
        ("\\lambda", "λ"), ("\\mu", "μ"), ("\\sigma", "σ"), ("\\sum", "∑"), ("\\rightarrow", "→"), ("\\to", "→"), ("\\le", "≤"), ("\\ge", "≥"),
        ("\\left", ""), ("\\right", ""), ("\\,", " "), ("\\ ", " "), ("^2", "²"), ("^3", "³"), ("^{2}", "²"), ("^{3}", "³"),
    ]

    /// "$A = \pi r^2$" → "A = π r²". Only what sits between maths markers is touched.
    static func maths(_ text: String) -> String {
        guard text.contains("$") || text.contains("\\(") || text.contains("\\[") else { return text }
        var out = text
        for pattern in [#"\$\$(.+?)\$\$"#, #"\\\[(.+?)\\\]"#, #"\\\((.+?)\\\)"#, #"(?<![\w$])\$(?!\s)([^$\n]+?)(?<!\s)\$(?![\w$])"#] {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { continue }
            for m in re.matches(in: out, range: NSRange(out.startIndex..., in: out)).reversed() {
                guard let whole = Range(m.range, in: out), let inner = Range(m.range(at: 1), in: out) else { continue }
                var body = String(out[inner])
                // A price like "$5 and $10" is not maths.
                if pattern.hasPrefix("(?<!"), body.range(of: #"[\\^_=+\-*/<>]|^[A-Za-z]$"#, options: .regularExpression) == nil { continue }
                body = body.replacingOccurrences(of: #"\\sqrt\s*\{([^{}]*)\}"#, with: "√($1)", options: .regularExpression)
                body = body.replacingOccurrences(of: #"\\(?:text|mathrm|mathbf)\s*\{([^{}]*)\}"#, with: "$1", options: .regularExpression)
                for _ in 0..<3 {   // fractions can sit inside fractions
                    body = body.replacingOccurrences(of: #"\\frac\s*\{([^{}]*)\}\s*\{([^{}]*)\}"#, with: "($1)/($2)", options: .regularExpression)
                }
                for (from, to) in symbols { body = body.replacingOccurrences(of: from, with: to) }
                out.replaceSubrange(whole, with: body.trimmingCharacters(in: .whitespaces))
            }
        }
        return out
    }
}

/// Milo's replies with their formatting: headings, bold and italic, lists, quotes, code and tables.
struct MarkdownText: View {
    let text: String

    var body: some View {
        let blocks = MarkdownBlock.parse(text)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in view(for: block) }
        }
    }

    @ViewBuilder private func view(for block: MarkdownBlock) -> some View {
        switch block {
        case .paragraph(let t):
            Text(MarkdownInline.attributed(t)).textSelection(.enabled)
        case .heading(let level, let t):
            Text(MarkdownInline.attributed(t))
                .font(level <= 1 ? .title3.bold() : level == 2 ? .headline : .subheadline.weight(.semibold))
                .padding(.top, 2)
                .accessibilityAddTraits(.isHeader)
        case .bullet(let indent, let t):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(indent == 0 ? "\u{2022}" : "\u{25E6}").foregroundStyle(.secondary)
                Text(MarkdownInline.attributed(t)).textSelection(.enabled)
            }
            .padding(.leading, CGFloat(min(indent, 3)) * 14)
        case .numbered(let indent, let marker, let t):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(marker).monospacedDigit().foregroundStyle(.secondary)
                Text(MarkdownInline.attributed(t)).textSelection(.enabled)
            }
            .padding(.leading, CGFloat(min(indent, 3)) * 14)
        case .quote(let t):
            Text(MarkdownInline.attributed(t))
                .italic()
                .textSelection(.enabled)
                .padding(.leading, 10)
                .overlay(alignment: .leading) { Capsule().fill(Color.white.opacity(0.35)).frame(width: 3) }
        case .code(let language, let code):
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(language.isEmpty ? "code" : language).font(.caption2).foregroundStyle(.secondary)
                    Spacer()
                    Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = code }
                        .labelStyle(.iconOnly).font(.caption).foregroundStyle(.secondary)
                        .accessibilityLabel("Copy code")
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(code).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                        .fixedSize(horizontal: true, vertical: true)
                }
            }
            .padding(10)
            .background(Color.black.opacity(0.35), in: .rect(cornerRadius: 10))
        case .table(let header, let rows):
            ScrollView(.horizontal, showsIndicators: false) {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                    GridRow { ForEach(Array(header.enumerated()), id: \.offset) { Text(MarkdownInline.attributed($0.element)).font(.subheadline.weight(.semibold)) } }
                    Divider().overlay(Color.white.opacity(0.3))
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        GridRow { ForEach(Array(row.enumerated()), id: \.offset) { Text(MarkdownInline.attributed($0.element)).font(.subheadline) } }
                    }
                }
            }
        case .rule:
            Divider().overlay(Color.white.opacity(0.3))
        }
    }
}
