// SPDX-License-Identifier: AGPL-3.0-or-later
import AVFoundation
import Foundation
import OpenSkyCore

/// Plays recordings through the real voice pipeline at natural speed and reports what it decided, and when.
struct Verdict: Sendable { var file: String, woke = false, commit: String? = nil, named = false, delay = 0, guessLead = 0, guesses = 0, raw: [String] = [] }

func listen(_ path: String, wake: [String], hints: [String], mode: TurnTaker.Mode = .asleep, speed: Double = 1, fast: Bool = true, doze: Double = 0) async throws -> Verdict {
    let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
    let format = file.processingFormat
    final class State: @unchecked Sendable {
        let lock = NSLock(); var taker: TurnTaker, v: Verdict, silence = 0.0, position = 0.0, speechEnd = 0.0, guess: (String, Double)?, ear: Ear?
        init(_ t: TurnTaker, _ v: Verdict) { taker = t; self.v = v }
        func apply(_ acts: [TurnTaker.Act]) {
            for a in acts {
                switch a {
                case .wake: v.woke = true; ear?.dozing = false
                case .finalize: ear?.finalize()
                case .anticipate(let s, _): guess = (s, position); v.guesses += 1
                case .commit(let s, let n) where v.commit == nil:
                    v.commit = s; v.named = n; v.delay = Int((position - speechEnd) * 1000)
                    if let g = guess, PlanCache.key(g.0) == PlanCache.key(s) { v.guessLead = Int((position - g.1) * 1000) }
                default: break
                }
            }
        }
    }
    let st = State(TurnTaker(wake: WakeWord(wake)), Verdict(file: path))
    st.taker.set(mode, at: 0)
    let ear = Ear(language: Settings.language, hints: hints, fast: fast) { e in
        st.lock.lock(); defer { st.lock.unlock() }
        switch e {
        case .heard(let h): st.v.raw.append((h.final ? "■" : "·") + h.text); st.apply(st.taker.hear(h.text, final: h.final, start: h.start, end: h.end))
        case .loudness(_, let s, let p): st.silence = s; st.position = p; if s == 0 { st.speechEnd = p }; st.apply(st.taker.tick(silence: s, now: p))
        case .failed: break
        }
    }
    st.ear = ear
    try await ear.start(format)
    let block = AVAudioFrameCount(format.sampleRate * 0.04)
    func wait() async { try? await Task.sleep(for: .milliseconds(Int(40 / speed))) }
    func quiet() -> AVAudioPCMBuffer {
        let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: block)!; b.frameLength = block
        for c in 0..<Int(format.channelCount) { for i in 0..<Int(block) { b.floatChannelData![c][i] = Float.random(in: -0.0008...0.0008) } }
        return b
    }
    ear.dozing = doze > 0
    for _ in 0..<(8 + Int(doze / 0.04)) { ear.push(quiet()); await wait() }
    while file.framePosition < file.length {
        let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: block)!
        try file.read(into: b, frameCount: block)
        if b.frameLength == 0 { break }
        ear.push(b); await wait()
    }
    for _ in 0..<65 { ear.push(quiet()); await wait(); if st.lock.withLock({ st.v.commit != nil }) { break } }
    ear.stop()
    return st.lock.withLock { st.v }
}

func speak(_ text: String, voice: String, rate: Int, to dir: URL) throws -> String {
    let out = clip(text, voice, dir)
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/say"); p.arguments = ["-v", voice, "-r", "\(rate)", "-o", out, text]
    try p.run(); p.waitUntilExit()
    return out
}

/// Installed voices for a language. Their names are localised, so they are read from the system.
let germanVoices: [String] = {
    let p = Process(), o = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/say"); p.arguments = ["-v", "?"]; p.standardOutput = o
    try? p.run()
    let text = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    var names: [String] = []
    for line in text.split(separator: "\n") { if let r = line.range(of: " de_DE") { let n = line[..<r.lowerBound].trimmingCharacters(in: .whitespaces); if !names.contains(n) { names.append(n) } } }
    return names
}()

/// Runs every phrase with every voice, a few at a time, and prints what was understood.
func hearing(_ phrases: [String], wake: [String], fast: Bool, dir: URL, width: Int = 5) async throws {
    var jobs: [(String, String)] = []
    // Many phrases: one voice each. Few phrases: every voice.
    for (i, p) in phrases.enumerated() { if phrases.count > 6 { jobs.append((p, germanVoices[i % germanVoices.count])) } else { for v in germanVoices { jobs.append((p, v)) } } }
    for (p, v) in jobs where !FileManager.default.fileExists(atPath: clip(p, v, dir)) { _ = try speak(p, voice: v, rate: 190, to: dir) }
    try await withThrowingTaskGroup(of: (Int, Verdict).self) { g in
        var next = 0, rows = [Int: Verdict]()
        func add() { guard next < jobs.count else { return }; let i = next, j = jobs[i]; next += 1
            g.addTask { (i, try await listen(clip(j.0, j.1, dir), wake: wake, hints: wake, fast: fast)) } }
        for _ in 0..<width { add() }
        for try await (i, v) in g { rows[i] = v; add() }
        for i in jobs.indices { guard let v = rows[i] else { continue }
            print("\(v.woke ? "✓" : "✗") \(jobs[i].1.prefix(7).padding(toLength: 8, withPad: " ", startingAt: 0)) end+\(v.delay) lead \(v.guessLead) | \(jobs[i].0) → \(v.commit ?? "–")   [\(v.raw.last ?? "")]") }
        let ok = rows.values.filter { $0.woke && $0.commit != nil }
        let d = ok.map(\.delay).sorted()
        print("woke \(rows.values.filter(\.woke).count)/\(jobs.count), committed \(ok.count), delay p50 \(d.isEmpty ? 0 : d[d.count / 2]) ms")
    }
}
func clip(_ text: String, _ voice: String, _ dir: URL) -> String {
    var h: UInt64 = 5381; for b in (voice + text).utf8 { h = h &* 33 &+ UInt64(b) }
    return dir.appendingPathComponent("\(h).aiff").path
}
