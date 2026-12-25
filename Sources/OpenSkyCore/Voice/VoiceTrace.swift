// SPDX-License-Identifier: AGPL-3.0-or-later
import Accelerate
import Foundation

/// How a voice sounds from where the microphone stands: how loud and how high. It exists only in memory and names nobody.
public struct Voice: Sendable, Equatable {
    /// dB of the voiced parts.
    public var level: Double
    /// Hz.
    public var pitch: Double
    public init(level: Double, pitch: Double) { self.level = level; self.pitch = pitch }

    /// dB quieter and semitones apart.
    public func distance(to caller: Voice) -> (quieter: Double, apart: Double) { (caller.level - level, abs(12 * log2(pitch / caller.pitch))) }
    /// Is this clearly someone else than the person who said the name? Only strong evidence counts: a wrong yes costs a repeated
    /// sentence, so a slightly different tone of voice must pass.
    public func isOther(than caller: Voice) -> Bool {
        let (quieter, apart) = distance(to: caller)
        return quieter > 14 || apart > 8 || (quieter > 6 && apart > 4)
    }
}

/// Remembers level and pitch of the last seconds.
public struct VoiceTrace: Sendable {
    private var frames: [(at: Double, db: Double, pitch: Double)] = []
    private var tail: [Float] = [], rate = 0.0
    public init() {}

    public mutating func add(_ x: UnsafePointer<Float>, count: Int, rate source: Double, at: Double) {
        let step = max(1, Int(source / 8000))
        rate = source / Double(step)
        var small = [Float](repeating: 0, count: count / step)
        guard !small.isEmpty else { return }
        let filter = [Float](repeating: 1 / Float(step), count: step)
        vDSP_desamp(x, vDSP_Stride(step), filter, &small, vDSP_Length(small.count), vDSP_Length(step))
        tail += small
        let window = Int(rate * 0.06)
        guard tail.count >= window else { return }
        tail = Array(tail.suffix(window))
        var rms: Float = 0
        vDSP_rmsqv(tail, 1, &rms, vDSP_Length(window))
        let db = 20 * log10(Double(rms) + 1e-7)
        guard db > -58, let p = Self.pitch(tail, rate) else { return }
        frames.append((at, db, p))
        if let first = frames.first, at - first.at > 20 { frames.removeAll { at - $0.at > 15 } }
    }
    /// The fundamental frequency, or nil for noise, consonants and mixtures.
    static func pitch(_ x: [Float], _ rate: Double) -> Double? {
        let low = Int(rate / 400), high = Int(rate / 70), n = x.count - high - 1
        guard n > high / 2 else { return nil }
        var best: Float = 0, r = [Float](repeating: 0, count: high + 2), base: Float = 0
        x.withUnsafeBufferPointer { b in
            let p = b.baseAddress!
            vDSP_svesq(p, 1, &base, vDSP_Length(n))
            for lag in (low - 1)...(high + 1) {
                var dot: Float = 0, other: Float = 0
                vDSP_dotpr(p, 1, p + lag, 1, &dot, vDSP_Length(n)); vDSP_svesq(p + lag, 1, &other, vDSP_Length(n))
                r[lag] = dot / max(1e-9, (base * other).squareRoot())
                if lag >= low, lag <= high { best = max(best, r[lag]) }
            }
        }
        guard best > 0.6 else { return nil }
        // The first strong peak is the pitch, later ones are its multiples.
        guard let lag = (low...high).first(where: { r[$0] >= best * 0.88 && r[$0] >= r[$0 - 1] && r[$0] >= r[$0 + 1] }) else { return nil }
        return rate / Double(lag)
    }
    /// The voice between two positions. `nil` if too little was said to tell.
    public func voice(from: Double, to: Double) -> Voice? {
        // The recogniser often counts the pause before a sentence to it, and somebody else may have talked in between.
        // So only the last stretch without a long gap counts.
        var f = frames.filter { $0.at >= from - 0.1 && $0.at <= to + 0.1 }
        if let i = f.indices.dropFirst().last(where: { f[$0].at - f[$0 - 1].at > 1 }) { f = Array(f[i...]) }
        guard f.count >= 5 else { return nil }
        // Quiet frames are sentence ends or somebody further away.
        let loud = f.sorted { $0.db > $1.db }.prefix(max(5, f.count * 6 / 10))
        func median(_ v: [Double]) -> Double { v.sorted()[v.count / 2] }
        return Voice(level: median(loud.map(\.db)), pitch: median(loud.map(\.pitch)))
    }
}
