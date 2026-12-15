import Foundation
import PhononTTS

public struct VoiceID: RawRepresentable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
}

public struct RenderedAudio: Sendable {
    /// Mono, without any trailing pause.
    public let samples: [Float]
    public let sampleRate: Double
    public var words: [SpokenWord] = []
    public var duration: Double { Double(samples.count) / sampleRate }
}

public protocol Narrator: Sendable {
    func render(_ segment: ScriptSegment, voice: VoiceID) async throws -> RenderedAudio
}

public enum Engine: String, CaseIterable, Sendable {
    case neuralEngine, cpu
}

public actor PhononNarrator: Narrator {
    public nonisolated let voices: [String]
    public nonisolated let engine: Engine
    private let tts: Phonon
    private var voice: String?

    public static func load(models: URL, engine: Engine) async throws -> PhononNarrator {
        let tts = try await Phonon.load(
            models: models, language: .english, computeUnit: engine == .cpu ? .cpu : .neuralEngine)
        return PhononNarrator(tts: tts, engine: engine)
    }

    private init(tts: Phonon, engine: Engine) {
        self.tts = tts
        self.engine = engine
        voices = tts.voices
    }

    public func render(_ segment: ScriptSegment, voice: VoiceID) async throws -> RenderedAudio {
        if self.voice != voice.rawValue {
            try await tts.setVoice(voice.rawValue)
            self.voice = voice.rawValue
        }
        return RenderedAudio(samples: try await tts.synthesize(segment.spoken), sampleRate: Phonon.sampleRate)
    }
}
