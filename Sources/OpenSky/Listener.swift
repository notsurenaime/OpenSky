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
    enum State: Equatable { case off, starting, on, denied, failed(String) }
    var onAct: (TurnTaker.Act) -> Void = { _ in }
    var onLevel: (Double) -> Void = { _ in }
    var onState: (State) -> Void = { _ in }

    private let queue = DispatchQueue(label: "dev.opensky.listener", qos: .userInteractive)
    private var engine: AVAudioEngine?, sink: AVAudioSinkNode?, ear: Ear?
    private var taker = TurnTaker(wake: WakeWord(Settings.current.wakeWords))
    private var position = 0.0, wantsLevel = false, lastLevel = 0.0, generation = 0, failures = 0
    private(set) var state: State = .off
    private var watch: NSObjectProtocol?
    private let clock = NSLock()
    private var _voice = Date.distantPast
    /// When the person was last heard speaking.
    var lastVoice: Date { clock.withLock { _voice } }
    private var gather: AVAudioPCMBuffer?
    private var pending = false, received = 0, restarts = 0, restarted = Date.distantPast
    /// Set while a recording takes the place of the microphone. Only then is every word written to the journal.
    private var simulated = false

    func start(hints: [String]) {
        queue.async { [self] in
            generation += 1; let g = generation; pending = false
            tearDown(); set(.starting)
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
    func mode(_ m: TurnTaker.Mode, keep: Bool = false) { queue.async { [self] in
        if !keep { taker.set(m, at: position) }; ear?.dozing = m == .asleep; wantsLevel = m == .listening
        if m != .asleep { Attention.prepare() }
    } }
    /// Ends the current utterance now, for push to talk.
    func finishNow() { queue.async { [self] in
        ear?.finalize()
        queue.asyncAfter(deadline: .now() + 0.18) { [self] in deliver(taker.tick(silence: 9, now: position)) }
    } }

    private func set(_ s: State) { state = s; Trace.event("microphone", ["state": .string("\(s)".clipped(80))]); DispatchQueue.main.async { self.onState(s) } }
    private func fail(_ g: Int, _ text: String, _ hints: [String]) {
        guard g == generation else { return }
        Trace.event("listener_failed", ["message": .string(text)])
        tearDown(); failures += 1
        guard failures < 5 else { set(.failed(text)); return }
        queue.asyncAfter(deadline: .now() + Double(failures) * 0.8) { [self] in if g == generation { start(hints: hints) } }
    }
    private func tearDown() {
        if let watch { NotificationCenter.default.removeObserver(watch) }; watch = nil
        engine?.stop(); engine = nil; sink = nil; ear?.stop(); ear = nil; gather = nil
    }

    private func makeEar(_ g: Int, _ hints: [String]) -> Ear {
        Ear(language: Settings.language, hints: hints) { [weak self] e in self?.queue.async { self?.take(e, g, hints) } }
    }
    private func open(_ g: Int, _ hints: [String]) async throws {
        let engine = AVAudioEngine(), input = engine.inputNode
        if let d = Microphones.choose(), let unit = input.audioUnit {
            var n = d.number
            AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &n, UInt32(MemoryLayout<AudioDeviceID>.size))
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate, channels: 1, interleaved: false) else {
            throw SkyError(L("Kein Mikrofon gefunden.", "No microphone found."))
        }
        let ear = makeEar(g, hints)
        try await ear.start(mono)
        // A sink delivers small blocks. A tap would add up to 100 ms before the end of speech is noticed.
        let chunk = AVAudioFrameCount(mono.sampleRate * 0.03)
        let sink = AVAudioSinkNode { [weak self] _, frames, list in
            let l = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
            guard let data = l.first?.mData, let b = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: frames) else { return noErr }
            let stride = Int(l[0].mNumberChannels), from = data.assumingMemoryBound(to: Float.self), to = b.floatChannelData![0]
            for i in 0..<Int(frames) { to[i] = from[i * stride] }
            b.frameLength = frames
            self?.queue.async { self?.collect(b, chunk, g) }
            return noErr
        }
        engine.attach(sink); engine.connect(input, to: sink, format: format)
        engine.prepare(); try engine.start()
        queue.async { [self] in
            guard g == generation else { engine.stop(); ear.stop(); return }
            self.engine = engine; self.sink = sink; self.ear = ear; position = 0
            ear.dozing = taker.mode == .asleep
            watch = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
                self?.queue.async { self?.reconfigure(g, hints) }
            }
            set(.on)
            queue.asyncAfter(deadline: .now() + 30) { [self] in if g == generation { failures = 0 } }
        }
    }
    /// Devices were plugged in or removed. Setting up the microphone can report a change itself, and headphones report several
    /// in a row, so quick repeats wait longer and a stream that still delivers sound is left alone.
    private func reconfigure(_ g: Int, _ hints: [String]) {
        guard g == generation, !pending else { return }
        pending = true
        let quick = Date().timeIntervalSince(restarted) < 6
        restarts = quick ? restarts + 1 : 0
        let before = received
        queue.asyncAfter(deadline: .now() + min(6, 0.5 * pow(2, Double(restarts)))) { [self] in
            pending = false
            guard g == generation, received <= before || engine?.isRunning != true else { return }
            restarted = Date(); start(hints: hints)
        }
    }
    private func collect(_ b: AVAudioPCMBuffer, _ chunk: AVAudioFrameCount, _ g: Int) {
        guard g == generation, let ear else { return }
        received += 1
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
            deliver(taker.hear(h.text, final: h.final, start: h.start, end: h.end))
        case .loudness(let level, let silence, let p):
            position = p
            if silence == 0 { clock.withLock { _voice = Date() } }
            deliver(taker.tick(silence: silence, now: p))
            if wantsLevel, abs(level - lastLevel) > 0.03 { lastLevel = level; DispatchQueue.main.async { self.onLevel(level) } }
        case .failed(let t): fail(g, t, hints)
        }
    }
    private func deliver(_ acts: [TurnTaker.Act]) {
        for a in acts {
            if a == .finalize { ear?.finalize(); continue }
            if a == .wake { ear?.dozing = false; wantsLevel = true }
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
