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
    @ObservationIgnored private let cache: NarrationCache
    @ObservationIgnored private let warmup = AudioWarmup()
    @ObservationIgnored private var restoring: Task<Void, Never>?
    @ObservationIgnored private var rendering: Task<Void, Never>?
    @ObservationIgnored private var prefetchID: UUID?
    @ObservationIgnored private var maxLead = Double.infinity
    private let diagnosticRun: Bool
    private var store: SegmentStore?
    private var started = false
    private var inBackground = false
    private var lap = 0
    private var models: URL { PhononModels.defaultDirectory }

    // MARK: - Set-up

    init() {
        let environment = ProcessInfo.processInfo.environment
        diagnosticRun = ["LAB_ADD", "LAB_RUN", "XCTestConfigurationFilePath"].contains { environment[$0] != nil }
            || NSClassFromString("XCTestCase") != nil
        cache = diagnosticRun ? NarrationCache(root: URL.temporaryDirectory.appending(path: "LabNarrations")) : NarrationCache()
        if !diagnosticRun {
            Task.detached(priority: .background) {
                // Previous builds used an unprotected, per-session cache.
                try? FileManager.default.removeItem(at: URL.cachesDirectory.appending(path: "segments"))
            }
        }
        player.onNeedAudio = { [weak self] in self?.renderCurrent() }
        player.onFinish = { [weak self] in self?.finishedPlaying() }
    }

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
            guard let bundled = Bundle.main.url(forResource: "Models", withExtension: nil) else {
                throw CocoaError(.fileNoSuchFile)
            }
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
            if player.nextMissing != nil { player.pause() }
            state = .failed("\(error)")
            started = false
            LabLog.shared.write("load-failed", ["error": "\(error)"])
            return
        }
        if player.isPlaying, player.nextMissing != nil { renderCurrent() } else { warmIfIdle() }
        monitor()
        if let job = ProcessInfo.processInfo.environment["LAB_RUN"] { await run(job) }
    }

    /// Loads an article without playing it.
    func open(_ source: Source, at position: Player.Position = .init(segment: 0, time: 0), replace: Bool = false) {
        stop()
        let id = UUID(uuidString: source.id) ?? UUID()
        let entry = cache.entry(id: id, article: source.article, voice: source.voice ?? voice)
        let store = SegmentStore(entry: entry)
        maxLead = .infinity
        // An oversized active article may evict a prepared queue entry. Recheck on every handoff.
        warmup.reset()
        self.source = source
        segments = Script.segments(for: source.article)
        phrases = Phrases.split(segments)
        timings = [:]
        reading = Reading()
        player.load(store, title: source.article.title, site: source.site, artwork: source.image, estimates: segments.map(Self.estimate), at: position)
        self.store = store
        activePhrase = phrases.first { $0.segment == position.segment }?.id ?? 0
        elapsed = player.elapsed
        restoring = Task {
            guard !Task.isCancelled else { return }
            if replace { await cache.remove(entry) }
            guard !Task.isCancelled else { return }
            let cached = await cache.restore(entry, count: segments.count)
            guard !Task.isCancelled else { return }
            timings = cached.mapValues(\.words)
            player.restore(cached.mapValues(\.duration))
            elapsed = player.elapsed
            await cache.trim(keep: [entry])
            if !Task.isCancelled { warmIfIdle() }
        }
    }

    func close() {
        stop()
        player.unload()
        source = nil
        store = nil
        timings = [:]
        warmup.reset()
        Task { [weak self] in
            guard let self, store == nil else { return }
            await cache.trim()
        }
        warmIfIdle()
    }

    nonisolated static func estimate(_ segment: ScriptSegment) -> Double { Double(segment.text.count) * 0.048 + segment.pauseAfter }

    func phaseChanged(_ phase: ScenePhase) {
        let background = phase == .background
        guard background != inBackground else { return }
        inBackground = background
        LabLog.shared.write(background ? "entered-background" : "entered-foreground")
    }

    // MARK: - Listening

    func playOrPause() { player.toggle() }

    func listen(maxLead: Double = .infinity) {
        self.maxLead = maxLead
        player.play()
    }

    // Phonon has a mutable voice. Wait for a cancelled sentence to unwind before switching voices.
    private func replaceWorker(prefetching id: UUID? = nil, _ work: @escaping @MainActor () async -> Void) {
        let previous = rendering
        previous?.cancel()
        prefetchID = id
        rendering = Task(priority: id == nil ? .userInitiated : .utility) {
            await previous?.value
            guard !Task.isCancelled else { return }
            await work()
            guard !Task.isCancelled else { return }
            rendering = nil
            prefetchID = nil
            if player.isPlaying, player.nextMissing != nil { renderCurrent() } else { warmIfIdle() }
        }
    }

    private func renderCurrent() {
        if case .failed = state {
            // Try the voice again. start() pauses the player if it still can't load.
            Task { await start() }
            return
        }
        guard state == .ready, let store, let source else { return }
        if let rendering, !rendering.isCancelled, prefetchID == nil { return }
        let voice = VoiceID(rawValue: source.voice ?? voice)
        replaceWorker { [self] in
            let begin = ContinuousClock.now
            await restoring?.value
            guard !Task.isCancelled else { return }
            let pipeline = Pipeline()
            while let next = player.nextMissing {
                while player.lead > maxLead, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(250)) }
                guard !Task.isCancelled else { return }
                let segment = segments[next]
                do {
                    let audio = try await renderWithFallback(segment, voice: voice, pipeline: pipeline)
                    guard let saved = try await cache.save(audio, pause: segment.pauseAfter, id: next,
                                                           in: store.entry, active: store.entry),
                          !Task.isCancelled else { return }
                    timings[next] = saved.words
                    player.add(next, duration: saved.duration)
                } catch {
                    guard !Task.isCancelled else { return }
                    notice = "Rendering failed: \(error)"
                    LabLog.shared.write("render-failed", ["sentence": next, "error": "\(error)"])
                    player.pause()
                    return
                }
                let report = await pipeline.report
                guard !Task.isCancelled else { return }
                reading.speed = report.realtimeFactor
                reading.rendered = report.rawSeconds
                reading.sentences = report.segments
                if reading.firstAudio == nil { reading.firstAudio = (ContinuousClock.now - begin) / .seconds(1) }
            }
            reading.finishedIn = (ContinuousClock.now - begin) / .seconds(1)
            await log(pipeline, event: "article-rendered", source: source.id)
        }
    }

    // MARK: - Pre-rendering

    func setUpcoming(_ articles: [SavedArticle]) {
        guard !diagnosticRun else { return }
        warmup.update(articles, excluding: source?.id)
        warmIfIdle()
    }

    func preRender(_ article: SavedArticle) {
        guard !diagnosticRun, let job = AudioWarmup.Job(article) else { return }
        warmup.add(job)
        warmIfIdle()
    }

    func removeAudio(for id: UUID) {
        warmup.remove(id)
        if prefetchID == id {
            // Cancellation also reaches a save already waiting to enter the cache actor.
            rendering?.cancel()
            warmIfIdle()
        }
        Task { await cache.remove(article: id) }
    }

    private func warmIfIdle() {
        guard !diagnosticRun, longTestEnds == nil, state == .ready,
              rendering == nil || rendering?.isCancelled == true,
              let job = warmup.next(excluding: source?.id) else { return }
        let entry = job.entry(in: cache, voice: voice)
        let queue = warmup.queue
        let keep = Set(queue.map { $0.entry(in: cache, voice: voice) })
        let voice = VoiceID(rawValue: voice)
        replaceWorker(prefetching: job.id) { [self] in
            let script = await Task.detached(priority: .utility) { Script.segments(for: job.article) }.value
            let cached = await cache.restore(entry, count: script.count)
            let pipeline = Pipeline()
            do {
                for segment in script where cached[segment.id] == nil {
                    guard !Task.isCancelled, warmup.queue == queue, warmup.next(excluding: source?.id) == job else { return }
                    let audio = try await renderWithFallback(segment, voice: voice, pipeline: pipeline)
                    guard !Task.isCancelled, warmup.queue == queue, warmup.next(excluding: source?.id) == job else { return }
                    if try await cache.save(audio, pause: segment.pauseAfter, id: segment.id,
                                            in: entry, active: store?.entry, protecting: keep) == nil { break }
                }
            } catch {
                guard !Task.isCancelled else { return }
                LabLog.shared.write("pre-render-failed", ["error": "\(error)"])
            }
            if !Task.isCancelled { warmup.finish(job) }
        }
    }

    func renderAgain() {
        guard let source else { return }
        open(source, at: player.position(), replace: true)
        listen()
    }

    func change(voice name: String) {
        guard name != voice || source?.voice != nil else { return }
        voice = name
        UserDefaults.standard.set(name, forKey: "voice")
        warmup.reset()
        source?.voice = nil
        if let source {
            let wasPlaying = player.isPlaying
            open(source, at: player.position())
            if wasPlaying { listen() }
        } else {
            rendering?.cancel()
            warmIfIdle()
        }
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
        restoring?.cancel()
        prefetchID = nil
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
