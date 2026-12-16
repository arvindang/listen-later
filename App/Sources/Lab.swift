import Foundation
import ListenKit
import Observation
import PhononTTS
import SwiftUI
import UIKit

@MainActor @Observable
final class Lab {
    struct Source: Identifiable {
        let id: String
        let article: Article
        var voice: String?
        var site = "Listen Lab"
        var image: UIImage?
        var colors: ArticleColors
    }

    enum State: Equatable {
        case preparing(String)
        case ready
        case failed(String)
    }

    struct Reading: Equatable {
        var firstAudio: Double?
        var speed = 0.0
        var rendered = 0.0
        var sentences = 0
        var finishedIn: Double?
    }

    private(set) var state = State.preparing("Starting")
    /// What is loaded in the player.
    private(set) var source: Source?
    /// Bundled articles for the speed and long-play tests.
    private(set) var samples: [Source] = []
    private(set) var segments: [ScriptSegment] = []
    private(set) var phrases: [Phrase] = []
    private(set) var timings: [Int: [SpokenWord]] = [:]
    private(set) var activePhrase = 0
    private(set) var elapsed = 0.0
    private(set) var reading = Reading()
    private(set) var voices: [String] = []
    private(set) var loadSeconds = 0.0
    private(set) var activeEngine = Engine.neuralEngine
    private(set) var notice: String?
    private(set) var thermal = LabLog.thermal
    private(set) var memoryMB = LabLog.memoryMB
    private(set) var longTestEnds: Date?
    private(set) var voice = UserDefaults.standard.string(forKey: "voice") ?? "Easton"
    var engine = Engine.neuralEngine
    let player = Player()
    @ObservationIgnored var onFinish: () -> Void = {}

    private var narrators: [Engine: PhononNarrator] = [:]
    private var rendering: Task<Void, Never>?
    private var store: SegmentStore?
    private var started = false
    private var inBackground = false
    private var lap = 0
    private var models: URL { PhononModels.defaultDirectory }

    // MARK: - Set-up

    init() { SegmentStore.removeAll() }

    func start() async {
        guard !started else { return }
        started = true
        samples = [("memories", "Harper"), ("bills", "Easton"), ("evolution", "Hugh")].compactMap { name, voice in
            guard let url = Bundle.main.url(forResource: name, withExtension: "json", subdirectory: "Articles"),
                  let article = try? JSONDecoder().decode(Article.self, from: Data(contentsOf: url)) else { return nil }
            return Source(id: name, article: article, voice: voice, colors: ArticleColors(article.title))
        }
        do {
            state = .preparing("Copying the voice")
            let bundled = Bundle.main.url(forResource: "Models", withExtension: nil)!
            let models = models
            try await Task.detached { _ = try PhononModels.install(bundled: bundled, to: models) }.value
            let first = Phonon.needsCompiling(models)
            state = .preparing(first ? "Preparing the voice for this iPhone" : "Loading the voice")
            let t = ContinuousClock.now
            let narrator = try await narrator(for: .neuralEngine)
            loadSeconds = (ContinuousClock.now - t) / .seconds(1)
            voices = narrator.voices
            state = .ready
            LabLog.shared.write("loaded", ["seconds": loadSeconds, "firstTime": first, "device": Self.device,
                                           "os": UIDevice.current.systemVersion, "installedMB": Self.size(of: models)])
        } catch {
            state = .failed("\(error)")
            LabLog.shared.write("load-failed", ["error": "\(error)"])
            return
        }
        monitor()
        if let job = ProcessInfo.processInfo.environment["LAB_RUN"] { await run(job) }
    }

    /// Loads an article without playing it.
    func open(_ source: Source, at position: Player.Position = .init(segment: 0, time: 0)) {
        guard let store = try? SegmentStore() else { return }
        stop()
        self.source = source
        segments = Script.segments(for: source.article)
        phrases = Phrases.split(segments)
        timings = [:]
        reading = Reading()
        player.load(store, title: source.article.title, site: source.site, artwork: source.image, estimates: segments.map(Self.estimate), at: position)
        self.store = store
        activePhrase = phrases.first { $0.segment == position.segment }?.id ?? 0
        elapsed = player.elapsed
    }

    func close() {
        stop()
        source = nil
    }

    nonisolated static func estimate(_ segment: ScriptSegment) -> Double { Double(segment.text.count) * 0.048 + segment.pauseAfter }

    func phaseChanged(_ phase: ScenePhase) {
        let background = phase == .background
        guard background != inBackground else { return }
        inBackground = background
        LabLog.shared.write(background ? "entered-background" : "entered-foreground")
    }

    // MARK: - Listening

    func playOrPause() {
        if rendering == nil { listen() } else { player.toggle() }
    }

    /// Starts the voice and plays as soon as there is enough audio.
    /// - Parameter maxLead: stop rendering while this many seconds are waiting, so a long test keeps
    ///   rendering throughout instead of finishing in the first minute.
    func listen(maxLead: Double = .infinity) {
        guard let store, let source else { return }
        rendering?.cancel()
        let segments = segments
        let voice = VoiceID(rawValue: source.voice ?? voice)
        player.onFinish = { [weak self] in self?.finishedPlaying() }
        player.play()
        rendering = Task {
            while case .preparing = state { try? await Task.sleep(for: .milliseconds(100)) }
            guard state == .ready, !Task.isCancelled else { return }
            let begin = ContinuousClock.now
            let pipeline = Pipeline()
            while let next = player.nextMissing {
                while player.lead > maxLead, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(250)) }
                guard !Task.isCancelled else { return }
                let segment = segments[next]
                do {
                    let audio = try await renderWithFallback(segment, voice: voice, pipeline: pipeline)
                    guard !Task.isCancelled else { return }
                    try store.save(audio.samples, pause: segment.pauseAfter, id: segment.id)
                    timings[segment.id] = audio.words
                    player.add(segment.id, duration: audio.duration + segment.pauseAfter)
                } catch {
                    guard !Task.isCancelled else { return }
                    notice = "Rendering failed: \(error)"
                    LabLog.shared.write("render-failed", ["sentence": segment.id, "error": "\(error)"])
                    player.pause()
                    rendering = nil
                    return
                }
                let report = await pipeline.report
                reading.speed = report.realtimeFactor
                reading.rendered = report.rawSeconds
                reading.sentences = report.segments
                if reading.firstAudio == nil { reading.firstAudio = (ContinuousClock.now - begin) / .seconds(1) }
            }
            reading.finishedIn = (ContinuousClock.now - begin) / .seconds(1)
            await log(pipeline, event: "article-rendered", source: source.id)
        }
    }

    func renderAgain() {
        guard let source else { return }
        open(source, at: player.position())
        listen()
    }

    func change(voice name: String) {
        voice = name
        UserDefaults.standard.set(name, forKey: "voice")
        source?.voice = nil
        if player.isPlaying { renderAgain() } else if let source { open(source, at: player.position()) }
    }

    func play(from phrase: Phrase) {
        let words = timings[phrase.segment] ?? []
        let start = words.indices.contains(phrase.range.lowerBound) ? words[phrase.range.lowerBound].start : 0
        player.seek(to: .init(segment: phrase.segment, time: start))
        track()
        if !player.isPlaying { playOrPause() }
    }

    /// Keeps the highlighted phrase and the clock in step with what is heard. Runs only while on screen.
    func follow() async {
        while !Task.isCancelled {
            track()
            try? await Task.sleep(for: .milliseconds(40))
        }
    }

    func track() {
        let p = player.position()
        // A touch early, so the text arrives with the voice and not after it.
        let time = p.time + 0.12 * Double(player.speed)
        let inSegment = phrases.filter { $0.segment == p.segment }
        let words = timings[p.segment] ?? []
        let phrase = inSegment.last { words.indices.contains($0.range.lowerBound) && words[$0.range.lowerBound].start <= time } ?? inSegment.first
        if let phrase, phrase.id != activePhrase { activePhrase = phrase.id }
        let now = player.elapsed
        if abs(now - elapsed) >= 0.2 { elapsed = now }
    }

    func stop() {
        rendering?.cancel()
        rendering = nil
        player.pause()
    }

    /// iOS can refuse the Neural Engine in the background, so fall back to the CPU for that sentence.
    private func renderWithFallback(_ segment: ScriptSegment, voice: VoiceID, pipeline: Pipeline) async throws -> RenderedAudio {
        do {
            let audio = try await pipeline.render(segment, voice: voice, with: narrator(for: engine))
            activeEngine = engine
            return audio
        } catch where engine == .neuralEngine && !Task.isCancelled {
            LabLog.shared.write("neural-engine-refused", ["sentence": segment.id, "error": "\(error)"])
            notice = "Neural Engine refused in the background, using the CPU"
            activeEngine = .cpu
            return try await pipeline.render(segment, voice: voice, with: narrator(for: .cpu))
        }
    }

    private func narrator(for engine: Engine) async throws -> PhononNarrator {
        if let n = narrators[engine] { return n }
        let n = try await PhononNarrator.load(models: models, engine: engine)
        narrators[engine] = n
        return n
    }

    // MARK: - Long test

    func startLongTest(minutes: Double = 60) {
        longTestEnds = .now.addingTimeInterval(minutes * 60)
        lap = 0
        guard let first = samples.first else { return }
        open(first)
        LabLog.shared.write("long-test-started", ["minutes": minutes, "engine": engine.rawValue])
        listen(maxLead: 45)
    }

    func stopLongTest() {
        LabLog.shared.write("long-test-ended", ["laps": lap, "stalls": player.stalls])
        longTestEnds = nil
        stop()
    }

    private func finishedPlaying() {
        LabLog.shared.write("article-played", ["source": source?.id ?? "", "stalls": player.stalls, "stalledSeconds": player.stalledSeconds])
        guard let ends = longTestEnds else { return onFinish() }
        guard ends > .now else { return stopLongTest() }
        lap += 1
        open(samples[lap % samples.count])
        listen(maxLead: 45)
    }

    private func monitor() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        Task { [weak self] in
            var tick = 0
            while let self {
                try? await Task.sleep(for: .seconds(2))
                thermal = LabLog.thermal
                memoryMB = LabLog.memoryMB
                tick += 1
                if longTestEnds != nil, tick % 5 == 0 {
                    LabLog.shared.write("sample", [
                        "lead": player.lead, "speed": reading.speed, "stalls": player.stalls, "lap": lap,
                        "engine": activeEngine.rawValue, "battery": Double(UIDevice.current.batteryLevel), "playing": player.isPlaying])
                }
            }
        }
    }

    // MARK: - Unattended runs, started from the Mac

    private func run(_ job: String) async {
        if let speed = ProcessInfo.processInfo.environment["LAB_SPEED"].flatMap(Float.init) { player.speed = speed }
        switch job {
        case "bench":
            UIApplication.shared.isIdleTimerDisabled = true
            for engine in Engine.allCases {
                for source in samples {
                    do {
                        let narrator = try await narrator(for: engine)
                        let pipeline = Pipeline()
                        let t = ContinuousClock.now
                        var first: Double?
                        for segment in Script.segments(for: source.article) {
                            _ = try await pipeline.render(segment, voice: VoiceID(rawValue: source.voice ?? voice), with: narrator)
                            first = first ?? (ContinuousClock.now - t) / .seconds(1)
                        }
                        await log(pipeline, event: "bench", source: source.id, extra: ["engine": engine.rawValue, "firstSentence": first ?? 0])
                    } catch {
                        LabLog.shared.write("bench-failed", ["engine": engine.rawValue, "error": "\(error)"])
                    }
                }
            }
            LabLog.shared.write("bench-done")
        case let job where job.hasPrefix("long:"):
            startLongTest(minutes: Double(job.dropFirst(5)) ?? 5)
        default: break
        }
    }

    private func log(_ pipeline: Pipeline, event: String, source: String, extra: [String: Any] = [:]) async {
        let r = await pipeline.report
        LabLog.shared.write(event, [
            "source": source, "sentences": r.segments, "audioSeconds": r.rawSeconds, "renderSeconds": r.renderSeconds,
            "processSeconds": r.processSeconds, "speed": r.realtimeFactor, "engine": activeEngine.rawValue,
        ].merging(extra) { $1 })
    }

    static var device: String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    static func size(of directory: URL) -> Int {
        let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.totalFileAllocatedSizeKey])
        let bytes = files?.compactMap { ($0 as? URL).flatMap { try? $0.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize } }
            .reduce(0, +) ?? 0
        return bytes / 1_000_000
    }
}
