import AVFoundation

/// Rendered sentences as raw audio files, so playback never waits on the voice and memory stays flat.
struct SegmentStore: Sendable {
    let directory: URL
    static let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!

    init() throws {
        directory = URL.cachesDirectory.appending(path: "segments/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.none])
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }

    static func removeAll() {
        try? FileManager.default.removeItem(at: URL.cachesDirectory.appending(path: "segments"))
    }

    func save(_ samples: [Float], pause: Double, id: Int) throws {
        let padded = samples + [Float](repeating: 0, count: Int(pause * Self.format.sampleRate))
        try padded.withUnsafeBytes { try Data($0).write(to: url(id), options: .noFileProtection) }
    }

    func buffer(_ id: Int, from start: Double = 0) -> AVAudioPCMBuffer? {
        guard var data = try? Data(contentsOf: url(id)), !data.isEmpty else { return nil }
        let frame = min(Int(start * Self.format.sampleRate), data.count / MemoryLayout<Float>.size - 1)
        data = data.dropFirst(max(0, frame) * MemoryLayout<Float>.size)
        let frames = AVAudioFrameCount(data.count / MemoryLayout<Float>.size)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        data.withUnsafeBytes { raw in
            UnsafeMutableRawPointer(buffer.floatChannelData![0]).copyMemory(from: raw.baseAddress!, byteCount: raw.count)
        }
        return buffer
    }

    private func url(_ id: Int) -> URL { directory.appending(path: "\(id).pcm") }
}
