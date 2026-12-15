import AVFoundation
import Foundation
import ListenKit

// listen-render <models> <article.json> <voice> <out.m4a> [cpu]
let args = CommandLine.arguments
guard args.count >= 5 else {
    print("usage: listen-render <models> <article.json> <voice> <out.m4a> [cpu]")
    exit(2)
}
let article = try JSONDecoder().decode(Article.self, from: Data(contentsOf: URL(filePath: args[2])))
let narrator = try await PhononNarrator.load(models: URL(filePath: args[1]), engine: args.contains("cpu") ? .cpu : .neuralEngine)
let pipeline = Pipeline()
var audio: [Float] = []
var timeline: [[String: Any]] = []
let rate = 24_000.0
for segment in Script.segments(for: article) {
    let r = try await pipeline.render(segment, voice: VoiceID(rawValue: args[3]), with: narrator)
    timeline.append(["t": Double(audio.count) / rate, "dur": r.duration, "text": segment.text,
                     "words": r.words.map { [$0.text, $0.start, $0.end] as [Any] }])
    audio += r.samples + [Float](repeating: 0, count: Int(segment.pauseAfter * rate))
}
let out = URL(filePath: args[4])
do {
    let file = try AVAudioFile(forWriting: out, settings: [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000,
    ])
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(audio.count))!
    buffer.frameLength = buffer.frameCapacity
    audio.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: $0.count) }
    try file.write(from: buffer)
}
try JSONSerialization.data(withJSONObject: timeline).write(to: out.deletingPathExtension().appendingPathExtension("json"))
let r = await pipeline.report
print(String(format: "%@: %.1f min, %d sentences, %.1fx real time, clean-up and loudness took %.2fs, trimmed %.1fs at joins and %.1fs in %d pauses, %.1f LUFS",
             out.lastPathComponent, Double(audio.count) / rate / 60, r.segments, r.realtimeFactor, r.processSeconds,
             r.cleanup.trimmedAtEdges, r.cleanup.trimmedInside, r.cleanup.longPauses, Loudness.measure(audio, sampleRate: rate) ?? 0))
