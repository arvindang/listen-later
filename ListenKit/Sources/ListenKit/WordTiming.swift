import Accelerate
import Foundation

public struct SpokenWord: Sendable, Hashable {
    /// As written, with its punctuation.
    public let text: String
    /// Seconds from the start of the segment.
    public let start: Double
    public let end: Double
}

/// Estimates when each word is spoken. Phonon doesn't report this, so word lengths come from spelling and
/// are pinned to the pauses found in the audio. The weights were fitted to about 3,500 words in three voices.
public enum WordTiming {
    private static let shortestPause = 0.1

    public static func words(in text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).reduce(into: []) { out, token in
            if !token.contains(where: { $0.isLetter || $0.isNumber }), !out.isEmpty {
                out[out.count - 1] += " " + token
            } else {
                out.append(String(token))
            }
        }
    }

    public static func align(_ text: String, samples: [Float], sampleRate: Double) -> [SpokenWord] {
        let words = words(in: text)
        guard !words.isEmpty, !samples.isEmpty else { return [] }
        let n = words.count
        let total = Double(samples.count) / sampleRate
        let pauses = pauses(in: samples, sampleRate: sampleRate)
        let voiced = total - pauses.reduce(0) { $0 + $1.upperBound - $1.lowerBound }

        let lengths = words.enumerated().map { expectedLength(of: $1, endsPhrase: $0 == n - 1 || endsPhrase($1)) }
        let scale = voiced / lengths.reduce(0, +)
        let expected = lengths.reduce(into: [0.0]) { $0.append($0.last! + $1 * scale) }

        // Positions with the pauses taken out, so they compare directly with `expected`.
        var skipped = 0.0
        var marks = [0.0]
        for p in pauses {
            marks.append(p.lowerBound - skipped)
            skipped += p.upperBound - p.lowerBound
        }
        marks.append(voiced)

        let anchors = match(marks: marks, expected: expected, pauses: pauses, words: words)
        var bounds = [Double](repeating: 0, count: n + 1)
        for (a, b) in zip(anchors, anchors.dropFirst()) {
            let stretch = (marks[b.mark] - marks[a.mark]) / (expected[b.word] - expected[a.word])
            for w in a.word...b.word { bounds[w] = marks[a.mark] + (expected[w] - expected[a.word]) * stretch }
        }

        func clock(_ t: Double, afterPause: Bool) -> Double {
            zip(marks.dropFirst(), pauses).reduce(t) { sum, pair in
                let passed = pair.0 < t - 1e-6 || (afterPause && abs(pair.0 - t) <= 1e-6)
                return passed ? sum + pair.1.upperBound - pair.1.lowerBound : sum
            }
        }
        return (0..<n).map {
            SpokenWord(text: words[$0], start: $0 == 0 ? 0 : clock(bounds[$0], afterPause: true),
                       end: $0 == n - 1 ? total : clock(bounds[$0 + 1], afterPause: false))
        }
    }

    // MARK: - Matching pauses to gaps between words

    private struct Anchor: Hashable { let mark: Int; let word: Int }

    /// Finds the pairing of pauses and word gaps that stretches the expected lengths least.
    private static func match(marks: [Double], expected: [Double], pauses: [Range<Double>], words: [String]) -> [Anchor] {
        let n = words.count
        let last = marks.count - 1
        let pauseLengths = pauses.map { $0.upperBound - $0.lowerBound }
        let skip = ([0] + pauseLengths).reduce(into: [Double]()) { $0.append(($0.last ?? 0) + $1) }
        var cost = [[Double]](repeating: [Double](repeating: .infinity, count: n + 1), count: marks.count)
        var from = [Anchor: Anchor]()
        cost[0][0] = 0
        for m in 1...last {
            let gaps = m == last ? n..<(n + 1) : 1..<max(n, 1)
            for w in gaps where m == last || abs(expected[w] - marks[m]) <= max(0.8, 0.3 * marks[last]) {
                let unpunctuated = m == last || endsPhrase(words[w - 1]) ? 0 : 1.5 * min(pauseLengths[m - 1], 0.3)
                for pm in 0..<m {
                    for pw in 0..<w where cost[pm][pw] < .infinity {
                        let actual = marks[m] - marks[pm]
                        let guess = expected[w] - expected[pw]
                        guard actual > 0.01, guess > 0.01 else { continue }
                        let stretch = log(actual / guess)
                        let c = cost[pm][pw] + stretch * stretch * min(guess, 1.5) + unpunctuated + skip[m - 1] - skip[pm]
                        if c < cost[m][w] {
                            cost[m][w] = c
                            from[Anchor(mark: m, word: w)] = Anchor(mark: pm, word: pw)
                        }
                    }
                }
            }
        }
        var path = [Anchor(mark: last, word: n)]
        while let previous = from[path.last!] { path.append(previous) }
        if path.last != Anchor(mark: 0, word: 0) { path = [path[0], Anchor(mark: 0, word: 0)] }
        return path.reversed()
    }

    private static func pauses(in x: [Float], sampleRate: Double) -> [Range<Double>] {
        let hop = Int(sampleRate * 0.005)
        let levels = stride(from: 0, to: x.count / hop * hop, by: hop).map { vDSP.rootMeanSquare(x[$0..<($0 + hop)]) }
        guard !levels.isEmpty else { return [] }
        let threshold = levels.sorted()[Int(Double(levels.count - 1) * 0.95)] * pow(10, -30 / 20)
        var out: [Range<Double>] = []
        var i = 0
        while i < levels.count {
            guard levels[i] < threshold else { i += 1; continue }
            var j = i
            while j < levels.count, levels[j] < threshold { j += 1 }
            let length = Double((j - i) * hop) / sampleRate
            if i > 0, j < levels.count, length >= shortestPause {
                out.append(Double(i * hop) / sampleRate..<Double(j * hop) / sampleRate)
            }
            i = j
        }
        return out
    }

    // MARK: - Expected length

    static func endsPhrase(_ word: String) -> Bool {
        word.last { !"\"”’')]".contains($0) }.map { ".,;:!?…—–-".contains($0) } ?? false
    }

    private static let vowels = Set("aeiouy")

    private static func expectedLength(of word: String, endsPhrase: Bool) -> Double {
        let said = asSaid(word)
        var groups = 0
        var previousWasVowel = false
        for c in said.hasSuffix("e") && said.count > 1 ? said.dropLast() : said[...] {
            let v = vowels.contains(c)
            if v, !previousWasVowel { groups += 1 }
            previousWasVowel = v
        }
        let consonants = said.count { !vowels.contains($0) }
        let sounds = Double(max(groups, 1))
        return 0.136 + 0.034 * sounds + 0.027 * Double(consonants) + (endsPhrase ? 0.06 + 0.02 * sounds : 0)
    }

    private static func asSaid(_ word: String) -> String {
        var w = word.replacing("%", with: "percent").replacing("&", with: "and")
        if w.contains("$") { w = w.replacing("$", with: "") + "dollars" }
        w = w.replacing(/(\d),(?=\d)/) { "\($0.1)" }
        w = w.replacing(/\.(\d+)/) { "point" + $0.1.map { spell(Int(String($0))!) }.joined() }
        w = w.replacing(/\d{1,12}/) { m in
            let n = Int(m.0)!
            let isYear = m.0.count == 4 && ((1100..<2000).contains(n) || (2010..<2100).contains(n))
            return isYear ? spell(n / 100) + (n % 100 == 0 ? "hundred" : spell(n % 100)) : spell(n)
        }
        let letters = w.filter { $0.isASCII && $0.isLetter }
        if (2...5).contains(letters.count), letters.allSatisfy(\.isUppercase) {
            return letters.lowercased().map { "\($0)ee" }.joined()
        }
        return letters.lowercased()
    }

    private static func spell(_ n: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .spellOut
        f.locale = Locale(identifier: "en_US")
        return (f.string(from: n as NSNumber) ?? "").filter(\.isLetter)
    }
}
