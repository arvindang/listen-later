import Foundation

/// A few words shown together on the player, like one line of lyrics.
public struct Phrase: Sendable, Identifiable, Hashable {
    public let id: Int
    public let segment: Int
    /// Positions in the segment's words.
    public let range: Range<Int>
    public let words: [String]
    public let isHeading: Bool
    public let startsSentence: Bool
    public let startsBlock: Bool
    public var text: String { words.joined(separator: " ") }
}

public enum Phrases {
    private static let target = 42.0
    private static let longest = 72
    private static let joiners: Set<String> = [
        "and", "but", "or", "so", "because", "which", "who", "that", "when", "while", "where", "if", "than", "as", "though",
    ]
    private static let prepositions: Set<String> = [
        "in", "on", "at", "to", "for", "with", "from", "by", "of", "into", "about", "over", "after", "before", "through", "between",
    ]

    public static func split(_ segments: [ScriptSegment]) -> [Phrase] {
        var out: [Phrase] = []
        for segment in segments {
            let words = WordTiming.words(in: segment.text)
            let ranges = segment.isHeading ? [0..<words.count] : ranges(words)
            for (i, range) in ranges.enumerated() {
                out.append(Phrase(id: out.count, segment: segment.id, range: range, words: Array(words[range]),
                                  isHeading: segment.isHeading, startsSentence: i == 0, startsBlock: i == 0 && segment.startsBlock))
            }
        }
        return out
    }

    /// Picks line breaks that keep lines near the target length and fall where a reader would breathe.
    static func ranges(_ words: [String]) -> [Range<Int>] {
        let n = words.count
        guard n > 0 else { return [] }
        let ends = words.reduce(into: [0]) { $0.append($0.last! + $1.count + 1) }
        var best = [0.0] + [Double](repeating: .infinity, count: n)
        var from = [Int](repeating: 0, count: n + 1)
        for end in 1...n {
            for start in 0..<end {
                let length = ends[end] - ends[start] - 1
                guard length <= longest || end - start == 1 else { continue }
                let off = (Double(length) - target) / target
                var cost = best[start] + (start == 0 && end == n && off < 0 ? 0 : off * off)
                if end - start == 1, n > 1 { cost += 1 }
                if end < n { cost += breakCost(words[end - 1], words[end]) }
                if cost < best[end] { best[end] = cost; from[end] = start }
            }
        }
        var out: [Range<Int>] = []
        var end = n
        while end > 0 { out.append(from[end]..<end); end = from[end] }
        return out.reversed()
    }

    private static func breakCost(_ before: String, _ after: String) -> Double {
        if WordTiming.endsPhrase(before), !before.hasSuffix("-") { return 0.05 }
        let next = after.lowercased().filter(\.isLetter)
        let previous = before.lowercased()
        if joiners.contains(previous) || prepositions.contains(previous) || ["the", "a", "an"].contains(previous) { return 1.5 }
        if joiners.contains(next) { return 0.25 }
        return prepositions.contains(next) ? 0.45 : 0.9
    }
}
