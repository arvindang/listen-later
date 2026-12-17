import AVFoundation
import MediaPlayer
import Observation
import UIKit

/// Plays rendered sentences back to back. Counts any moment it runs out of audio.
@MainActor @Observable
final class Player {
    private(set) var current = 0
    private(set) var isPlaying = false { didSet { if isPlaying != oldValue { onToggle() } } }
    private(set) var stalls = 0
    private(set) var stalledSeconds = 0.0
    var speed = Player.savedSpeed {
        didSet {
            pitch.rate = speed
            updateNowPlaying()
            // A speed set for an unattended run isn't the listener's choice.
            if ProcessInfo.processInfo.environment["LAB_SPEED"] == nil { UserDefaults.standard.set(speed, forKey: "speed") }
        }
    }
    private static var savedSpeed: Float {
        let saved = UserDefaults.standard.float(forKey: "speed")
        return saved > 0 ? saved : 1
    }
    /// Seconds of audio ready without a gap, from the sentence now playing.
    var lead: Double {
        var sum = 0.0
        var i = current
        while i < durations.count, rendered.contains(i) { sum += durations[i]; i += 1 }
        return sum
    }

    struct Position: Equatable {
        var segment: Int
        var time: Double
    }

    /// The whole article's length: exact for what is rendered, estimated for the rest.
    private(set) var totalSeconds = 0.0
    /// The sentence to render next: the first one missing from here on, then whatever was skipped.
    var nextMissing: Int? {
        durations.indices.dropFirst(current).first { !rendered.contains($0) } ?? durations.indices.first { !rendered.contains($0) }
    }

    @ObservationIgnored var onFinish: () -> Void = {}
    /// Called at the end of each sentence, on pause and after a jump.
    @ObservationIgnored var onMove: (Position) -> Void = { _ in }
    @ObservationIgnored var onToggle: () -> Void = {}
    @ObservationIgnored var onNeedAudio: () -> Void = {}
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let pitch = AVAudioUnitTimePitch()
    private var store: SegmentStore?
    private var info: [String: Any] = [:]
    private var durations: [Double] = []
    private var rendered = Set<Int>()
    private let cushion = 3.0
    private var scheduledUpTo = 0
    private var inFlight = 0
    private var generation = 0
    private var stallStart: ContinuousClock.Instant?
    private let window = 8
    /// Where each scheduled sentence starts on the node's own clock, in seconds.
    @ObservationIgnored private var starts: [Int: Double] = [:]
    @ObservationIgnored private var nextStart = 0.0
    @ObservationIgnored private var resumeAt = Position(segment: 0, time: 0)
    @ObservationIgnored private var lastPosition = Position(segment: 0, time: 0)

    init() {
        pitch.rate = speed
        engine.attach(node)
        engine.attach(pitch)
        engine.connect(node, to: pitch, format: SegmentStore.format)
        engine.connect(pitch, to: engine.mainMixerNode, format: SegmentStore.format)
        if ProcessInfo.processInfo.environment["LAB_MUTE"] != nil { engine.mainMixerNode.outputVolume = 0 }
        observeSystem()
        setUpRemote()
    }

    /// - Parameter estimates: expected length of each sentence, replaced as they are rendered.
    func load(_ store: SegmentStore, title: String, site: String, artwork: UIImage?, estimates: [Double], at start: Position) {
        generation += 1
        node.stop()
        self.store = store
        info = [MPMediaItemPropertyTitle: title, MPMediaItemPropertyArtist: site]
        if let artwork {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: artwork.size) { @Sendable _ in artwork }
        }
        durations = estimates
        rendered = []
        totalSeconds = estimates.reduce(0, +)
        let start = estimates.indices.contains(start.segment) ? start : Position(segment: 0, time: 0)
        current = start.segment
        restart(at: start)
        stalls = 0
        stalledSeconds = 0
        stallStart = nil
        isPlaying = false
    }

    func unload() {
        generation += 1
        node.stop()
        isPlaying = false
        store = nil
        durations = []
        rendered = []
        current = 0
        totalSeconds = 0
        restart(at: Position(segment: 0, time: 0))
        info = [:]
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    func restore(_ cached: [Int: Double]) {
        for (index, duration) in cached where durations.indices.contains(index) {
            durations[index] = duration
            rendered.insert(index)
        }
        totalSeconds = durations.reduce(0, +)
        fill()
        if isPlaying { updateNowPlaying() }
    }

    func add(_ segment: Int, duration: Double) {
        totalSeconds += duration - durations[segment]
        durations[segment] = duration
        rendered.insert(segment)
        fill()
    }

    func play() {
        guard store != nil, !durations.isEmpty else { return }
        if current >= durations.count, !durations.isEmpty { seek(to: Position(segment: 0, time: 0)) }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try AVAudioSession.sharedInstance().setActive(true)
            if !engine.isRunning { try engine.start() }
            node.play()
            isPlaying = true
            fill()
            if nextMissing != nil { onNeedAudio() }
            updateNowPlaying()
        } catch {
            LabLog.shared.write("play-failed", ["error": "\(error)"])
        }
    }

    func pause() {
        let wasPlaying = isPlaying
        node.pause()
        isPlaying = false
        // Pausing twice isn't a move. Dating it now would beat a newer position from another device.
        if wasPlaying { onMove(position()) }
        updateNowPlaying()
    }

    func toggle() { isPlaying ? pause() : play() }

    func seek(to target: Position) {
        guard durations.indices.contains(target.segment) else { return }
        let wasPlaying = isPlaying
        generation += 1
        node.stop()
        stallStart = nil
        current = target.segment
        restart(at: target)
        fill()
        onMove(target)
        if wasPlaying { play() } else { updateNowPlaying() }
    }

    func seek(toSeconds seconds: Double) {
        var left = min(max(0, seconds), max(0, totalSeconds - 0.5))
        for (i, d) in durations.enumerated() {
            if left < d { return seek(to: Position(segment: i, time: left)) }
            left -= d
        }
    }

    func skip(_ seconds: Double) { seek(toSeconds: elapsed + seconds) }

    var elapsed: Double {
        let p = position()
        return durations.prefix(p.segment).reduce(0, +) + p.time
    }

    /// What is being heard right now, allowing for the delay of the speed control and of wireless headphones.
    func position() -> Position {
        guard let now = nodeTime else { return lastPosition }
        let delay = (pitch.auAudioUnit.latency + engine.outputNode.presentationLatency) * Double(speed)
        let heard = now - delay
        guard let (segment, start) = starts.filter({ $0.value <= heard }).max(by: { $0.key < $1.key }) else { return lastPosition }
        let earliest = segment == resumeAt.segment ? resumeAt.time : 0
        lastPosition = Position(segment: segment, time: min(max(heard - start, earliest), durations[segment]))
        return lastPosition
    }

    private var nodeTime: Double? {
        guard engine.isRunning, let render = node.lastRenderTime, render.isSampleTimeValid,
              let time = node.playerTime(forNodeTime: render) else { return nil }
        let rendered = Double(time.sampleTime) / time.sampleRate
        guard isPlaying, render.isHostTimeValid else { return rendered }
        // The node reports once per audio buffer; fill in the time since.
        let since = AVAudioTime.seconds(forHostTime: mach_absolute_time()) - AVAudioTime.seconds(forHostTime: render.hostTime)
        return rendered + max(-0.1, min(since, 0.1)) * Double(speed)
    }

    private func restart(at target: Position) {
        scheduledUpTo = target.segment
        inFlight = 0
        starts = [:]
        nextStart = 0
        resumeAt = target
        lastPosition = target
    }

    private func fill() {
        guard let store else { return }
        if inFlight == 0 {
            // Starting from nothing: wait for a few seconds of audio, or the end of the article.
            guard lead >= cushion || (current..<max(current, durations.count)).allSatisfy(rendered.contains) else { return }
            nextStart = max(nextStart, nodeTime ?? nextStart)
        }
        while scheduledUpTo < durations.count, rendered.contains(scheduledUpTo), inFlight < window {
            let cut = scheduledUpTo == resumeAt.segment && starts.isEmpty ? min(resumeAt.time, max(0, durations[scheduledUpTo] - 0.1)) : 0
            guard let buffer = store.buffer(scheduledUpTo, from: cut) else {
                // Caches can be purged while an article is open. Don't strand the player on a hole.
                rendered.remove(scheduledUpTo)
                if isPlaying { onNeedAudio() }
                return
            }
            if let start = stallStart {
                stalledSeconds += (ContinuousClock.now - start) / .seconds(1)
                stallStart = nil
                LabLog.shared.write("stall-ended", ["sentence": scheduledUpTo, "totalStalled": stalledSeconds])
            }
            let g = generation
            let index = scheduledUpTo
            starts[index] = nextStart - cut
            nextStart += Double(buffer.frameLength) / SegmentStore.format.sampleRate
            scheduledUpTo += 1
            inFlight += 1
            node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { @Sendable [weak self] _ in
                Task { @MainActor in self?.played(index, generation: g) }
            }
        }
    }

    private func played(_ index: Int, generation g: Int) {
        guard g == generation else { return }
        inFlight -= 1
        current = index + 1
        starts[index - 1] = nil
        fill()
        if inFlight == 0, current < durations.count, isPlaying, stallStart == nil {
            stalls += 1
            stallStart = .now
            LabLog.shared.write("stall", ["sentence": current])
        }
        updateNowPlaying()
        if current >= durations.count {
            isPlaying = false
            onFinish()
        } else {
            onMove(Position(segment: current, time: 0))
        }
    }

    // MARK: - System

    private func observeSystem() {
        let center = NotificationCenter.default
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init) ?? []
            MainActor.assumeIsolated {
                if type == .began { self?.pause() } else if options.contains(.shouldResume) { self?.play() }
            }
        }
        center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isPlaying else { return }
                self.seek(to: self.lastPosition)
            }
        }
    }

    private func setUpRemote() {
        let remote = MPRemoteCommandCenter.shared()
        remote.playCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.play() }; return .success }
        remote.pauseCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.pause() }; return .success }
        remote.togglePlayPauseCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.toggle() }; return .success }
        remote.skipForwardCommand.preferredIntervals = [15]
        remote.skipForwardCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.skip(15) }; return .success }
        remote.skipBackwardCommand.preferredIntervals = [15]
        remote.skipBackwardCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.skip(-15) }; return .success }
        remote.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let seconds = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            MainActor.assumeIsolated { self?.seek(toSeconds: seconds) }
            return .success
        }
    }

    private func updateNowPlaying() {
        guard !info.isEmpty else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info.merging([
            MPMediaItemPropertyPlaybackDuration: totalSeconds,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(speed) : 0,
        ]) { $1 }
    }
}
