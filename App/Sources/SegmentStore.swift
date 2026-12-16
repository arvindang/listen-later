import AVFoundation
import ListenKit

/// Adapts one cached narration to the player's 24 kHz mono buffers.
struct SegmentStore: Sendable {
    let entry: NarrationCache.Entry
    static let format = AVAudioFormat(standardFormatWithSampleRate: NarrationCache.sampleRate, channels: 1)!

    func buffer(_ id: Int, from start: Double = 0) -> AVAudioPCMBuffer? {
        guard let pcm = entry.pcm(id) else { return nil }
        let count = pcm.count / MemoryLayout<Float>.size
        let frame = min(max(0, Int(start * Self.format.sampleRate)), count - 1)
        let frames = AVAudioFrameCount(count - frame)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        pcm.dropFirst(frame * MemoryLayout<Float>.size).withUnsafeBytes { raw in
            UnsafeMutableRawPointer(buffer.floatChannelData![0]).copyMemory(from: raw.baseAddress!, byteCount: raw.count)
        }
        return buffer
    }
}
