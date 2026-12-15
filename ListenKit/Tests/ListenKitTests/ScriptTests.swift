import Foundation
import Testing
@testable import ListenKit

private nonisolated(unsafe) let cases = try! JSONSerialization.jsonObject(
    with: Data(contentsOf: Bundle.module.url(forResource: "script-cases", withExtension: "json")!)) as! [String: [[Any]]]

@Test func speakable() {
    for c in cases["speakable"]! { #expect(Script.speakable(c[0] as! String) == c[1] as! String) }
}

@Test func sentences() {
    for c in cases["sentences"]! { #expect(Script.sentences(in: c[0] as! String) == c[1] as! [String]) }
}

@Test func cleanupShortensPausesAndEdges() {
    let rate = 24_000.0
    let tone = (0..<24_000).map { 0.3 * sin(Float($0) * 0.06) }
    let quiet = [Float](repeating: 0, count: 24_000)
    var stats = CleanupStats()
    let out = Cleanup()(quiet + tone + quiet + tone + quiet, sampleRate: rate, stats: &stats)
    #expect(abs(Double(out.count) / rate - 2.45) < 0.05)
    #expect(stats.longPauses == 1)
}

@Test func loudnessReachesTarget() {
    let tone = (0..<240_000).map { 0.02 * sin(2 * .pi * 997 * Float($0) / 24_000) }
    var loudness = Loudness()
    #expect(abs(Loudness.measure(loudness.apply(tone, sampleRate: 24_000), sampleRate: 24_000)! + 16) < 0.2)
}

@Test func wordsFollowPauses() {
    // Two bursts of "speech" around a pause: the word after the comma has to start when the sound returns.
    let rate = 24_000.0
    func tone(_ s: Double) -> [Float] { (0..<Int(s * rate)).map { 0.3 * sin(Float($0) * 0.05) } }
    let audio = tone(0.9) + [Float](repeating: 0, count: Int(0.3 * rate)) + tone(1.5)
    let words = WordTiming.align("In the morning, everybody walked down there", samples: audio, sampleRate: rate)
    #expect(words.map(\.text) == ["In", "the", "morning,", "everybody", "walked", "down", "there"])
    #expect(abs(words[2].end - 0.9) < 0.02)
    #expect(abs(words[3].start - 1.2) < 0.02)
    #expect(abs(words[6].end - 2.7) < 0.001)
    #expect(zip(words, words.dropFirst()).allSatisfy { $0.start < $0.end && $0.end <= $1.start + 1e-6 })
    #expect(WordTiming.words(in: "keep changing – and “how”") == ["keep", "changing –", "and", "“how”"])
}

@Test func phrasesKeepEveryWord() {
    let text = "It was late, and the kitchen smelled of smoke because nobody had opened the window since the turkey went in."
    let segments = Script.segments(for: Article(title: "Smoke", blocks: [.init(type: .para, text: text)]))
    let phrases = Phrases.split(segments)
    #expect(phrases.filter { !$0.isHeading }.map(\.text).joined(separator: " ") == text)
    #expect(phrases.allSatisfy { $0.text.count <= 72 })
    #expect(phrases.count > 2)
}
