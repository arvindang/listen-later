import Foundation
import struct ListenKit.Article

/// Turns the lines of a PDF's pages into paragraphs and headings worth reading aloud.
/// PDFs only know lines, so paragraphs come from line lengths, punctuation and font sizes.
enum PDFText {
    struct Line: Hashable, Sendable {
        var text: String
        /// Font size in points, or 0 when unknown.
        var size: Double

        init(_ text: String, size: Double = 0) {
            self.text = text
            self.size = size
        }
    }

    static func blocks(_ pages: [[Line]]) -> [Article.Block] {
        let pages = withoutFurniture(pages.map { $0.map(tidy) })
        let lines = pages.flatMap { $0 }
        let body = bodySize(lines)
        // How long a line runs when a paragraph continues past it.
        let lengths = lines.filter { !isHeading($0, body: body) && $0.text.count >= 20 }.map(\.text.count).sorted()
        let full = lengths.isEmpty ? 60 : Double(lengths[lengths.count * 3 / 4])

        var out: [Article.Block] = []
        var paragraph = ""
        var heading = ""
        func flushParagraph() {
            if paragraph.contains(where: \.isLetter) { out.append(.init(type: .para, text: paragraph)) }
            paragraph = ""
        }
        func flushHeading() {
            if heading.contains(where: \.isLetter) { out.append(.init(type: .heading, text: heading)) }
            heading = ""
        }

        for (i, line) in lines.enumerated() {
            let text = line.text
            guard !text.isEmpty else {
                flushParagraph()
                flushHeading()
                continue
            }
            let next = lines[(i + 1)...].first { !$0.text.isEmpty }
            if isHeading(line, body: body) || (paragraph.isEmpty && looksLikeHeading(text, next: next, full: full)) {
                flushParagraph()
                heading += heading.isEmpty ? text : " " + text
                continue
            }
            flushHeading()
            var rest = Substring(text)
            if let bullet = rest.firstMatch(of: /^[•●▪◦‣∙·*–-]\s+/) {
                flushParagraph()
                rest = rest[bullet.range.upperBound...]
            } else if rest.contains(/^\(?\d{1,2}[.)]\s+\S/) {
                flushParagraph()
            }
            join(&paragraph, String(rest))
            let short = Double(rest.count) < full * 0.75
            if short, rest.last.map(ends.contains) == true { flushParagraph() }
        }
        flushParagraph()
        flushHeading()
        return readable(out)
    }

    /// The best title: the document's own, unless it's a leftover file name, then its first heading, then the file name.
    static func title(metadata: String?, blocks: [Article.Block], fileName: String?) -> String {
        if let metadata = metadata?.split(whereSeparator: \.isWhitespace).joined(separator: " "),
           metadata.count > 2, metadata.count <= 200, metadata.contains(where: \.isLetter),
           !metadata.contains(/(?i)\.(?:docx?|pdf|pptx?|indd|tex|rtf|pages|key|odt)$|^microsoft (?:word|powerpoint)|^untitled|^powerpoint presentation$|^slide \d+$|^document\d*$/) {
            return metadata
        }
        if let heading = blocks.prefix(4).first(where: { $0.type == .heading && $0.text.count <= 150 }) { return heading.text }
        if let fileName {
            let name = (fileName as NSString).deletingPathExtension.replacing(/[_]+/, with: " ")
                .trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { return name }
        }
        return blocks.first.map { String($0.text.prefix(80)) } ?? "PDF"
    }

    // MARK: - Lines

    private static let ends: Set<Character> = [".", "!", "?", ":", ";", "\"", "”", "’", ")", "…"]

    private static func tidy(_ line: Line) -> Line {
        let text = line.text.replacing("\u{00AD}", with: "").replacing("\u{FFFD}", with: "")
            .replacing("ﬁ", with: "fi").replacing("ﬂ", with: "fl").replacing("ﬀ", with: "ff").replacing("ﬃ", with: "ffi").replacing("ﬄ", with: "ffl")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return Line(text, size: line.size)
    }

    /// Lines broken with a hyphen join back into one word: "inter-" + "national" makes "international".
    private static func join(_ paragraph: inout String, _ line: String) {
        if paragraph.isEmpty {
            paragraph = line
        } else if paragraph.hasSuffix("-"), paragraph.dropLast().last?.isLetter == true, line.first?.isLowercase == true {
            paragraph.removeLast()
            paragraph += line
        } else {
            paragraph += " " + line
        }
    }

    /// The size most of the text is set in.
    private static func bodySize(_ lines: [Line]) -> Double {
        var weight: [Double: Int] = [:]
        for line in lines where line.size > 0 { weight[(line.size * 2).rounded() / 2, default: 0] += line.text.count }
        return weight.max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }?.key ?? 0
    }

    private static func isHeading(_ line: Line, body: Double) -> Bool {
        body > 0 && line.size >= body * 1.18 && line.text.count <= 150 && line.text.contains(where: \.isLetter)
    }

    /// A bold heading in the body size: a short line on its own, without a full stop, before a new sentence.
    private static func looksLikeHeading(_ text: String, next: Line?, full: Double) -> Bool {
        guard let next, Double(text.count) < full * 0.6, text.count <= 90,
              text.split(separator: " ").count <= 12,
              let first = text.first, first.isUppercase || first.isNumber,
              let last = text.last, !ends.contains(last), !",-–—".contains(last),
              next.text.first?.isUppercase == true else { return false }
        // "1 Introduction" or "Methods", but not the first line of a list or a sentence cut short.
        return text.filter(\.isLetter).count >= 3 && !text.contains(/^\d+[.)]\s/)
    }

    // MARK: - Headers, footers and page numbers

    /// How many lines at the top and bottom of a page can be a running header or footer.
    private static let edge = 3

    static func withoutFurniture(_ pages: [[Line]]) -> [[Line]] {
        var counts: [String: Int] = [:]
        for page in pages {
            for key in Set(edges(of: page).map { key(page[$0].text) }) { counts[key, default: 0] += 1 }
        }
        // On a short document, a line on every page; on a longer one, a line on at least three.
        let least = pages.count <= 3 ? max(2, pages.count) : 3
        let repeated = Set(counts.filter { $0.value >= least }.keys)
        return pages.map { page in
            let drop = Set(edges(of: page).filter { i in
                let text = page[i].text
                return isPageNumber(text) || (text.count <= 120 && repeated.contains(key(text)))
            })
            return page.indices.filter { !drop.contains($0) }.map { page[$0] }
        }
    }

    private static func edges(of page: [Line]) -> [Int] {
        let filled = page.indices.filter { !page[$0].text.isEmpty }
        return Array(Set(filled.prefix(edge) + filled.suffix(edge))).sorted()
    }

    /// Page 3 and page 4 share a footer even though their numbers differ.
    private static func key(_ text: String) -> String {
        text.lowercased().replacing(/\d+/, with: "#").filter { !$0.isWhitespace }
    }

    static func isPageNumber(_ text: String) -> Bool {
        text.contains(/^(?i)(?:page|p\.|pg\.?)?\s*[-–—|]?\s*(?:\d{1,4}|[ivxlc]{1,6})\s*[-–—|]?(?:\s*(?:of|\/)\s*\d{1,4})?$/)
    }

    // MARK: - Cleaning up

    private static let endings: Set = ["references", "bibliography", "works cited", "literature cited", "citations", "notes", "endnotes", "footnotes", "acknowledgments", "acknowledgements"]

    /// Stops at the reference list, and drops lines that don't read as text.
    private static func readable(_ blocks: [Article.Block]) -> [Article.Block] {
        var out: [Article.Block] = []
        for (i, block) in blocks.enumerated() {
            let name = block.text.lowercased().replacing(/^[\d.\s]+/, with: "").trimmingCharacters(in: .punctuationCharacters)
            if i > blocks.count / 2, block.text.count < 40, endings.contains(name) { break }
            // Mostly numbers: table cells and chart labels.
            let letters = block.text.filter(\.isLetter).count
            guard letters * 2 >= block.text.filter({ !$0.isWhitespace }).count else { continue }
            out.append(block)
        }
        while out.last?.type == .heading { out.removeLast() }
        return out
    }
}
