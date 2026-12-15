import Foundation

/// Brings a voice to podcast loudness (-16 LUFS). The gain settles over the first few sentences and
/// then holds, so volume doesn't drift within an article.
public struct Loudness: Sendable {
    public var target = -16.0
    public private(set) var gain: Float = 1
    private let settleSeconds = 20.0
    private var blocks: [Double] = []
    private var heard = 0.0

    public init() {}

    public mutating func apply(_ x: [Float], sampleRate: Double) -> [Float] {
        if heard < settleSeconds {
            blocks += Self.blockPowers(x, sampleRate: sampleRate)
            heard += Double(x.count) / sampleRate
            if let lufs = Self.integrated(blocks) { gain = Float(pow(10, (target - lufs) / 20)) }
        }
        return x.map { Self.limit($0 * gain) }
    }

    public static func measure(_ x: [Float], sampleRate: Double) -> Double? {
        integrated(blockPowers(x, sampleRate: sampleRate))
    }

    /// Transparent below 0.7, then bends smoothly towards a 0.84 (-1.5 dB) ceiling.
    private static func limit(_ v: Float) -> Float {
        let knee: Float = 0.7, ceiling: Float = 0.84
        let a = abs(v)
        guard a > knee else { return v }
        return (v < 0 ? -1 : 1) * (knee + (ceiling - knee) * tanh((a - knee) / (ceiling - knee)))
    }

    // ITU-R BS.1770 K-weighting and gating, 400 ms blocks with 75% overlap.
    private static func blockPowers(_ x: [Float], sampleRate fs: Double) -> [Double] {
        var shelf = Biquad.highShelf(fs), high = Biquad.highPass(fs)
        let y = x.map { high.step(shelf.step(Double($0))) }
        let size = Int(0.4 * fs), hop = Int(0.1 * fs)
        guard y.count >= size else { return [] }
        return stride(from: 0, through: y.count - size, by: hop).map { s in
            y[s..<(s + size)].reduce(0) { $0 + $1 * $1 } / Double(size)
        }
    }

    private static func integrated(_ blocks: [Double]) -> Double? {
        func lufs(_ p: Double) -> Double { -0.691 + 10 * log10(max(p, 1e-12)) }
        let loud = blocks.filter { lufs($0) > -70 }
        guard !loud.isEmpty else { return nil }
        let gate = lufs(loud.reduce(0, +) / Double(loud.count)) - 10
        let kept = loud.filter { lufs($0) > gate }
        return lufs(kept.reduce(0, +) / Double(kept.count))
    }

    private struct Biquad {
        let b0, b1, b2, a1, a2: Double
        var z1 = 0.0, z2 = 0.0

        mutating func step(_ x: Double) -> Double {
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            return y
        }

        static func highShelf(_ fs: Double) -> Biquad {
            let k = tan(.pi * 1681.974450955533 / fs), q = 0.7071752369554196
            let vh = pow(10, 3.999843853973347 / 20), vb = pow(vh, 0.4996667741545416)
            let a0 = 1 + k / q + k * k
            return Biquad(b0: (vh + vb * k / q + k * k) / a0, b1: 2 * (k * k - vh) / a0,
                          b2: (vh - vb * k / q + k * k) / a0, a1: 2 * (k * k - 1) / a0, a2: (1 - k / q + k * k) / a0)
        }

        static func highPass(_ fs: Double) -> Biquad {
            let k = tan(.pi * 38.13547087602444 / fs), q = 0.5003270373238773
            let a0 = 1 + k / q + k * k
            return Biquad(b0: 1, b1: -2, b2: 1, a1: 2 * (k * k - 1) / a0, a2: (1 - k / q + k * k) / a0)
        }
    }
}
