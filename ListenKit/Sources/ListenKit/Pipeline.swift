import Foundation

/// Voice, then silence clean-up, then loudness. One per article.
public actor Pipeline {
    public struct Report: Sendable {
        public var segments = 0
        public var rawSeconds = 0.0
        public var renderSeconds = 0.0
        public var processSeconds = 0.0
        public var cleanup = CleanupStats()
        public var realtimeFactor: Double { renderSeconds > 0 ? rawSeconds / renderSeconds : 0 }
    }

    public private(set) var report = Report()
    private let cleanup = Cleanup()
    private var loudness = Loudness()

    public init() {}

    public func render(_ segment: ScriptSegment, voice: VoiceID, with narrator: some Narrator) async throws -> RenderedAudio {
        let clock = ContinuousClock()
        let t0 = clock.now
        let raw = try await narrator.render(segment, voice: voice)
        let t1 = clock.now
        let trimmed = cleanup(raw.samples, sampleRate: raw.sampleRate, stats: &report.cleanup)
        let done = loudness.apply(trimmed, sampleRate: raw.sampleRate)
        let words = WordTiming.align(segment.text, samples: done, sampleRate: raw.sampleRate)
        report.segments += 1
        report.rawSeconds += raw.duration
        report.renderSeconds += (t1 - t0) / .seconds(1)
        report.processSeconds += (clock.now - t1) / .seconds(1)
        return RenderedAudio(samples: done, sampleRate: raw.sampleRate, words: words)
    }
}
