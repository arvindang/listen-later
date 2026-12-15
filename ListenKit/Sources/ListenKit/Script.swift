import Foundation

public struct ScriptSegment: Sendable, Identifiable, Hashable {
    public let id: Int
    /// As written, for display.
    public let text: String
    /// As sent to the voice.
    public let spoken: String
    public let isHeading: Bool
    public let startsBlock: Bool
    /// Seconds of silence after this segment.
    public let pauseAfter: Double
}

public struct PauseStyle: Sendable {
    public var sentence = 0.30
    public var paragraph = 0.60
    public var beforeHeading = 0.95
    public var afterHeading = 0.65
    public init() {}
}

public enum Script {
    public static func segments(for article: Article, pauses: PauseStyle = .init()) -> [ScriptSegment] {
        let blocks = [Article.Block(type: .heading, text: article.title)] + article.blocks
        var out: [ScriptSegment] = []
        for (b, block) in blocks.enumerated() {
            let isHeading = block.type == .heading
            let parts = isHeading ? [block.text] : sentences(in: block.text)
            let nextIsHeading = b + 1 < blocks.count && blocks[b + 1].type == .heading
            for (i, text) in parts.enumerated() {
                let last = i == parts.count - 1
                let pause = !last ? pauses.sentence
                    : nextIsHeading ? pauses.beforeHeading
                    : isHeading ? pauses.afterHeading : pauses.paragraph
                out.append(ScriptSegment(
                    id: out.count, text: text, spoken: speakable(endsSentence(text) ? text : text + "."),
                    isHeading: isHeading, startsBlock: i == 0, pauseAfter: pause))
            }
        }
        return out
    }

    // MARK: - Sentences

    private static let terminators: Set<Character> = [".", "!", "?", "…"]
    private static let closers: Set<Character> = ["\"", "”", "’", "'", ")", "]"]
    private static let openers: Set<Character> = ["\"", "“", "‘", "'", "(", "["]
    private static let abbreviations: Set<String> = [
        "dr", "mr", "mrs", "ms", "st", "vs", "jr", "sr", "prof", "inc", "ltd", "co", "gen", "sen", "rep", "gov",
        "e.g", "i.e", "etc", "no", "fig", "approx", "jan", "feb", "aug", "sept", "oct", "nov", "dec",
    ]
    private static let starters: Set<String> = [
        "the", "a", "an", "in", "on", "at", "it", "its", "this", "that", "these", "those", "he", "she", "they",
        "we", "i", "you", "but", "and", "so", "if", "when", "while", "as", "for", "there", "now", "then", "however",
    ]

    public static func sentences(in text: String) -> [String] {
        let c = Array(text)
        var out: [String] = []
        var start = 0
        var i = 0
        while i < c.count {
            guard terminators.contains(c[i]) else { i += 1; continue }
            let stop = i
            while i < c.count, terminators.contains(c[i]) { i += 1 }
            let run = i - stop
            while i < c.count, closers.contains(c[i]) { i += 1 }
            guard i < c.count else { break }
            guard c[i].isWhitespace else { continue }

            var n = i
            while n < c.count, c[n].isWhitespace || openers.contains(c[n]) { n += 1 }
            guard n < c.count else { break }
            if c[n].isLowercase { continue }
            if c[stop] == ".", run == 1 {
                let next = String(c[n...].prefix { $0.isLetter }).lowercased()
                if continues(after: word(endingAt: stop, in: c), next: next) { continue }
            }
            append(String(c[start..<i]), to: &out)
            start = i
        }
        append(String(c[start...]), to: &out)
        return out
    }

    private static func word(endingAt stop: Int, in c: [Character]) -> String {
        var s = stop
        while s > 0, !c[s - 1].isWhitespace, !openers.contains(c[s - 1]) { s -= 1 }
        return String(c[s..<stop])
    }

    /// Whether the full stop after `word` is part of an abbreviation, not the end of a sentence.
    private static func continues(after word: String, next: String) -> Bool {
        let initials = word.count == 1 && word.first!.isUppercase && word != "I"
        if initials { return true }
        let dotted = word.contains(".") && word.split(separator: ".").allSatisfy { $0.count == 1 && $0.first!.isLetter }
        if dotted { return !starters.contains(next) }
        return abbreviations.contains(word.lowercased()) && !(word.lowercased() == "no" && word != "No")
            && !(word.lowercased() == "etc" && starters.contains(next))
    }

    private static func append(_ s: String, to out: inout [String]) {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        if !t.contains(where: { $0.isLetter || $0.isNumber }), !out.isEmpty {
            out[out.count - 1] += t
        } else {
            out.append(t)
        }
    }

    private static func endsSentence(_ s: String) -> Bool {
        s.last { !closers.contains($0) }.map(terminators.contains) ?? false
    }

    // MARK: - Speakable text

    /// Phonon splits long sentences at full stops, including those in "U.S." and "10.9%", and garbles
    /// what follows. Writing them out avoids that.
    public static func speakable(_ text: String) -> String {
        var t = text
        t = t.replacing(/\b[Ee]\.g\.,?/) { _ in "for example," }
        t = t.replacing(/\b[Ii]\.e\.,?/) { _ in "that is," }
        t = t.replacing(/\b([ap])\.m\./) { "\($0.1.uppercased())M" }
        t = t.replacing(/\b(?:[A-Z]\.){2,}/) { m in
            let letters = m.0.filter { $0 != "." }
            let rest = t[m.range.upperBound...]
            return rest.allSatisfy { closers.contains($0) } ? letters + "." : letters
        }
        t = t.replacing(/\$(\d[\d,]*)\.(\d+) (thousand|million|billion|trillion)\b/) {
            "\($0.1) point \(spell($0.2)) \($0.3) dollars"
        }
        t = t.replacing(/\$(\d[\d,]*)\.(\d\d)\b/) { m in
            let cents = Int(m.2)!
            return "\(m.1) dollars" + (cents > 0 ? " and \(cents) cents" : "")
        }
        t = t.replacing(/\d[\d,]*(?:\.\d+)+/) { m in
            let p = m.0.split(separator: ".")
            return p.count == 2 ? "\(p[0]) point \(spell(p[1]))" : p.joined(separator: " point ")
        }
        t = t.replacing(/(\d|point(?: \d)+)%/) { "\($0.1) percent" }
        t = t.replacing(/(\d) GW\b/) { "\($0.1) gigawatts" }
        if !endsSentence(t) { t += "." }
        return t
    }

    private static func spell(_ digits: Substring) -> String {
        digits.map(String.init).joined(separator: " ")
    }
}
