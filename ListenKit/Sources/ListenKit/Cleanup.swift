import Accelerate

public struct CleanupStats: Sendable {
    public var trimmedAtEdges = 0.0
    public var trimmedInside = 0.0
    public var longPauses = 0
    public init() {}
}

/// Removes the silence a voice leaves around a sentence and shortens long pauses inside it.
public struct Cleanup: Sendable {
    public var longestPause = 0.38
    public var thresholdDB: Float = -38
    private let hop = 240

    public init() {}

    public func callAsFunction(_ input: [Float], sampleRate: Double, stats: inout CleanupStats) -> [Float] {
        let levels = levels(input)
        guard let loud = percentile95(levels) else { return input }
        let threshold = max(loud * pow(10, thresholdDB / 20), 1e-4)
        guard let first = levels.firstIndex(where: { $0 > threshold }),
              let last = levels.lastIndex(where: { $0 > threshold }) else { return input }

        let from = max(0, first * hop - Int(0.02 * sampleRate))
        let to = min(input.count, (last + 1) * hop + Int(0.05 * sampleRate))
        stats.trimmedAtEdges += Double(input.count - (to - from)) / sampleRate

        let x = Array(input[from..<to])
        let quiet = self.levels(x).map { $0 <= threshold }
        let cap = Int(longestPause * sampleRate)
        let fade = Int(0.006 * sampleRate)
        var out: [Float] = []
        out.reserveCapacity(x.count)
        var pos = 0
        var i = 0
        while i < quiet.count {
            guard quiet[i] else { i += 1; continue }
            var j = i
            while j < quiet.count, quiet[j] { j += 1 }
            let length = (j - i) * hop
            if length > cap {
                join(x[pos..<(i * hop + cap / 2)], to: &out, fade: fade)
                pos = j * hop - cap / 2
                stats.trimmedInside += Double(length - cap) / sampleRate
                stats.longPauses += 1
            }
            i = j
        }
        join(x[pos...], to: &out, fade: fade)
        fadeEdges(&out, count: Int(0.005 * sampleRate))
        return out
    }

    private func levels(_ x: [Float]) -> [Float] {
        stride(from: 0, to: x.count / hop * hop, by: hop).map { vDSP.rootMeanSquare(x[$0..<($0 + hop)]) }
    }

    private func percentile95(_ x: [Float]) -> Float? {
        guard !x.isEmpty else { return nil }
        return x.sorted()[Int(Double(x.count - 1) * 0.95)]
    }

    private func join(_ next: ArraySlice<Float>, to out: inout [Float], fade: Int) {
        guard out.count >= fade, next.count >= fade else { out += next; return }
        let base = out.count - fade
        for k in 0..<fade {
            let w = Float(k) / Float(fade)
            out[base + k] = out[base + k] * (1 - w) + next[next.startIndex + k] * w
        }
        out += next.dropFirst(fade)
    }

    private func fadeEdges(_ x: inout [Float], count: Int) {
        guard x.count > 2 * count else { return }
        for k in 0..<count {
            let w = Float(k) / Float(count)
            x[k] *= w
            x[x.count - 1 - k] *= w
        }
    }
}
