// SPDX-License-Identifier: AGPL-3.0-or-later
@preconcurrency import AVFoundation
import CoreAudio
import Foundation
import OpenSkyCore

/// Input devices. Listening through a Bluetooth headset would drop it to call quality, so automatic mode avoids that.
enum Microphones {
    struct Device: Identifiable, Hashable { var id: String, name: String, number: AudioDeviceID, bluetooth: Bool, builtIn: Bool }
    private static func get<T>(_ d: AudioObjectID, _ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ v: T) -> T? {
        var a = AudioObjectPropertyAddress(mSelector: s, mScope: scope, mElement: kAudioObjectPropertyElementMain), v = v, n = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutablePointer(to: &v) { AudioObjectGetPropertyData(d, &a, 0, nil, &n, $0) } == noErr ? v : nil
    }
    private static func text(_ d: AudioObjectID, _ s: AudioObjectPropertySelector) -> String { (get(d, s, kAudioObjectPropertyScopeGlobal, nil as Unmanaged<CFString>?) ?? nil)?.takeRetainedValue() as String? ?? "" }
    static var all: [Device] {
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain), n = UInt32(0)
        let sys = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(sys, &a, 0, nil, &n) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(n) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(sys, &a, 0, nil, &n, &ids) == noErr else { return [] }
        return ids.compactMap { d in
            var s = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain), size = UInt32(0)
            guard AudioObjectGetPropertyDataSize(d, &s, 0, nil, &size) == noErr, size > 0 else { return nil }
            let t = get(d, kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal, UInt32(0)) ?? 0
            guard t != kAudioDeviceTransportTypeAggregate else { return nil }
            return Device(id: text(d, kAudioDevicePropertyDeviceUID), name: text(d, kAudioObjectPropertyName), number: d,
                          bluetooth: t == kAudioDeviceTransportTypeBluetooth || t == kAudioDeviceTransportTypeBluetoothLE, builtIn: t == kAudioDeviceTransportTypeBuiltIn)
        }
    }
    static func choose() -> Device? {
        let list = all, wish = Settings.current.microphone
        if let d = list.first(where: { $0.id == wish }) { return d }
        let standard = get(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, kAudioObjectPropertyScopeGlobal, AudioDeviceID(0))
        let d = list.first { $0.number == standard }
        if let d, !d.bluetooth { return d }
        return list.first { $0.builtIn } ?? d
    }
}

/// Microphone, recogniser and turn taking. Everything runs on its own queue. Decisions arrive on the main thread.
final class Listener: @unchecked Sendable {
    enum State: Equatable { case off, starting, on, silent, denied, failed(String) }
    var onAct: (TurnTaker.Act) -> Void = { _ in }
    var onLevel: (Double) -> Void = { _ in }
    var onState: (State) -> Void = { _ in }

    private let queue = DispatchQueue(label: "dev.opensky.listener", qos: .userInteractive)
    private var capture: Capture?, ear: Ear?
    private var taker = TurnTaker(wake: WakeWord(Settings.current.wakeWords))
    /// The person who said the name last. Sentences without the name count only if they come from the same voice.
    private var caller: Voice?
    private var position = 0.0, wantsLevel = false, lastLevel = 0.0, generation = 0, failures = 0
    private(set) var state: State = .off
    private let clock = NSLock()
    private var _voice = Date.distantPast
    /// When the person was last heard speaking.
    var lastVoice: Date { clock.withLock { _voice } }
    private var gather: AVAudioPCMBuffer?
    private var pending = false, received = 0, sounded = false, hints: [String] = [], observing = false
    /// Set while a recording takes the place of the microphone. Only then is every word written to the journal.
    private var simulated = false

    func start(hints: [String]) {
        queue.async { [self] in
            generation += 1; let g = generation; self.hints = hints
            tearDown(); observe()
            if failures < Self.patience { set(.starting) }
            // A restart in the middle of a turn keeps the turn. The new audio stream starts at zero.
            let m = taker.mode
            position = 0; taker = TurnTaker(wake: WakeWord(Settings.current.wakeWords))
            if m != .asleep { taker.set(m, at: 0) }
            Task {
                guard await AVCaptureDevice.requestAccess(for: .audio) else { self.queue.async { if g == self.generation { self.set(.denied) } }; return }
                do { try await self.open(g, hints) } catch { self.queue.async { self.fail(g, error.localizedDescription, hints) } }
            }
        }
    }
    func stop() { queue.async { [self] in generation += 1; tearDown(); taker.set(.asleep, at: position); set(.off) } }
    /// `keep` leaves the words that followed the wake phrase in place.
    /// `fresh` forgets everything said before, so that an old "ja" never answers a new question.
    func mode(_ m: TurnTaker.Mode, keep: Bool = false, fresh: Bool = false) { queue.async { [self] in
        if fresh { taker.set(.asleep, at: position) }
        if m == .asleep { ear?.background = nil }
        if !keep { taker.set(m, at: position) }; ear?.dozing = m == .asleep; wantsLevel = m == .listening
        if m != .asleep { Attention.prepare() }
    } }
    /// Ends the current utterance now, for push to talk.
    func finishNow() { queue.async { [self] in
        ear?.finalize()
        queue.asyncAfter(deadline: .now() + 0.18) { [self] in deliver(taker.tick(silence: 9, now: position)) }
    } }

    private func set(_ s: State) { state = s; Trace.event("microphone", ["state": .string("\(s)".clipped(80))]); DispatchQueue.main.async { self.onState(s) } }
    private static let patience = 5
    private func fail(_ g: Int, _ text: String, _ hints: [String]) {
        guard g == generation else { return }
        Trace.event("listener_failed", ["message": .string(text)])
        tearDown(); failures += 1
        if failures == Self.patience { set(.failed(text)) }
        // It never gives up for good: a microphone may come back at any time.
        queue.asyncAfter(deadline: .now() + (failures < Self.patience ? Double(failures) * 0.8 : 30)) { [self] in if g == generation { start(hints: hints) } }
    }
    private func tearDown() {
        capture?.stop(); capture = nil; ear?.stop(); ear = nil; gather = nil
    }

    private func makeEar(_ g: Int, _ hints: [String]) -> Ear {
        Ear(language: Settings.language, hints: hints) { [weak self] e in self?.queue.async { self?.take(e, g, hints) } }
    }
    private func open(_ g: Int, _ hints: [String]) async throws {
        guard let d = Microphones.choose(), let capture = Capture(d.number, queue: queue, changed: { [weak self] in self?.changed() }) else {
            throw SkyError(L("Kein Mikrofon gefunden.", "No microphone found."))
        }
        let ear = makeEar(g, hints)
        try await ear.start(capture.format)
        queue.async { [self] in
            guard g == generation else { capture.stop(); ear.stop(); return }
            self.capture = capture; self.ear = ear; position = 0; sounded = false
            ear.dozing = taker.mode == .asleep
            let chunk = AVAudioFrameCount(capture.format.sampleRate * 0.03)
            do { try capture.start { [weak self] b in self?.queue.async { self?.collect(b, chunk, g) } } } catch { fail(g, error.localizedDescription, hints); return }
            supervise(g, since: received, checks: 0)
        }
    }
    /// A stream can stop without any error. Only arriving sound counts as a working microphone.
    private func supervise(_ g: Int, since before: Int, checks: Int) {
        queue.asyncAfter(deadline: .now() + 3) { [self] in
            guard g == generation, capture != nil else { return }
            if received == before { fail(g, L("Es kommt kein Ton an.", "No sound arrives."), hints); return }
            if checks == 2, !sounded, state == .on { set(.silent) }
            if checks == 10 { failures = 0 }
            supervise(g, since: received, checks: checks + 1)
        }
    }
    /// Another microphone may be the right one now, or the current one changed. Headphones report several changes in a row.
    private func changed() {
        guard !pending, state != .off, state != .denied, !simulated else { return }
        pending = true
        queue.asyncAfter(deadline: .now() + 0.4) { [self] in
            pending = false
            guard state != .off, state != .denied else { return }
            if let capture, capture.valid, Microphones.choose()?.number == capture.device { return }
            Trace.event("microphone_changed"); start(hints: hints)
        }
    }
    private func observe() {
        guard !observing else { return }
        observing = true
        for s in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice] {
            var a = AudioObjectPropertyAddress(mSelector: s, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, queue) { [weak self] _, _ in self?.changed() }
        }
    }
    private func collect(_ b: AVAudioPCMBuffer, _ chunk: AVAudioFrameCount, _ g: Int) {
        guard g == generation, let ear else { return }
        received += 1
        // Exact zeros come from a muted or blocked microphone. A quiet room is never exactly zero.
        if !sounded, let x = b.floatChannelData?[0], (0..<Int(b.frameLength)).contains(where: { x[$0] != 0 }) { sounded = true; set(.on) }
        else if state == .starting { set(.on) }
        if gather == nil { gather = AVAudioPCMBuffer(pcmFormat: b.format, frameCapacity: chunk + 8192) }
        guard let all = gather else { return }
        let room = min(b.frameLength, all.frameCapacity - all.frameLength)
        memcpy(all.floatChannelData![0] + Int(all.frameLength), b.floatChannelData![0], Int(room) * 4); all.frameLength += room
        if all.frameLength >= chunk { gather = nil; ear.push(all) }
    }
    private func take(_ e: Ear.Event, _ g: Int, _ hints: [String]) {
        guard g == generation else { return }
        switch e {
        case .heard(let h):
            if simulated { Trace.dialog("raw", ["text": .string(h.text), "final": .bool(h.final), "start": .double(h.start), "end": .double(h.end), "mode": .string("\(taker.mode)"), "at": .double(position)]) }
            // A name that was not understood leaves no trace otherwise. Only a first word that sounds like it is kept, and only during a test.
            if h.final, taker.mode == .asleep, Trace.testing, let f = h.text.words.first(where: { !["hey", "hallo", "ok", "okay"].contains($0) }) {
                let near = f.range(of: "^(?:s[kcg]|sch?k?[aeiy]|[ck]a?[iy]|open|off?en|oben)", options: .regularExpression) != nil && f.count <= 8
                if near { Trace.event("name_missed"); Trace.dialog("name_missed", ["word": .string(f)]) }
            }
            deliver(taker.hear(h.text, final: h.final, start: h.start, end: h.end))
        case .loudness(let level, let silence, let p):
            position = p
            if silence == 0 { clock.withLock { _voice = Date() } }
            deliver(taker.tick(silence: silence, now: p))
            if wantsLevel, abs(level - lastLevel) > 0.03 { lastLevel = level; DispatchQueue.main.async { self.onLevel(level) } }
        case .failed(let t): fail(g, t, hints)
        }
    }
    private func stranger() -> Bool {
        guard let caller, let v = ear?.voice(from: taker.span.from, to: taker.span.to) else { return false }
        return v.isOther(than: caller)
    }
    /// How a sentence arrived: loudness, room noise and the distance to the voice that said the name. No words, no pitch.
    private func measure(_ event: String, _ s: String, _ more: [String: JSON] = [:]) {
        var f = more
        f["words"] = .int(s.words.count); f["delay_ms"] = .int(Int((position - taker.span.to) * 1000))
        if let ear { f["room_db"] = .int(Int(ear.floor)) }
        if let v = ear?.voice(from: taker.span.from, to: taker.span.to) {
            f["level_db"] = .int(Int(v.level))
            if let caller { let d = v.distance(to: caller); f["quieter_db"] = .int(Int(d.quieter)); f["semitones"] = .int(Int(d.apart)) }
        }
        Trace.event(event, f)
    }
    private func deliver(_ acts: [TurnTaker.Act]) {
        for a in acts {
            if a == .finalize { ear?.finalize(); continue }
            if a == .wake { ear?.dozing = false; wantsLevel = true }
            switch a {
            case .wake, .commit(_, named: true):
                // Too short to tell means no comparison, never a comparison with whoever spoke before.
                caller = ear?.voice(from: taker.span.from, to: taker.span.to); ear?.background = caller.map { $0.level - 17 }
            case .partial(let s):
                // "Stopp" from the sofa behind must not end anything. Checked only where it matters.
                if taker.mode != .listening, TurnTaker.isStop(s), stranger() { continue }
            case .anticipate(_, named: false): if stranger() { continue }
            case .commit(let s, named: false): if stranger() {
                measure("other_voice", s)
                continue
            }
            default: break
            }
            if case .commit(let s, let named) = a { measure("voice", s, ["named": .bool(named)]) }
            DispatchQueue.main.async { self.onAct(a) }
        }
    }

    /// Feeds a recording instead of the microphone. Used by the automated interface tests.
    func simulate(_ path: String, hints: [String]) {
        queue.async { [self] in
            generation += 1; let g = generation; tearDown(); simulated = true
            Task {
                guard let file = try? AVAudioFile(forReading: URL(fileURLWithPath: path)) else { return }
                let f = file.processingFormat, ear = self.makeEar(g, hints), n = AVAudioFrameCount(f.sampleRate * 0.03)
                try? await ear.start(f)
                self.queue.async { self.ear = ear; self.position = 0; ear.dozing = self.taker.mode == .asleep; self.set(.on) }
                var next = ContinuousClock.now, lead = 90      // Quiet room first, so waking from doze is part of the test.
                while true {
                    let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: n)!
                    if lead > 0 { lead -= 1 } else if file.framePosition < file.length { try? file.read(into: b, frameCount: n) }
                    if b.frameLength == 0 { b.frameLength = n; for i in 0..<Int(n) { b.floatChannelData![0][i] = .random(in: -0.0006...0.0006) } }
                    self.queue.async { if g == self.generation { ear.push(b) } }
                    next += .milliseconds(30); try? await Task.sleep(until: next, clock: .continuous)
                    if self.queue.sync(execute: { g != self.generation }) { return }
                }
            }
        }
    }
}
