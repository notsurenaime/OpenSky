// SPDX-License-Identifier: AGPL-3.0-or-later
import AVFoundation
import CoreAudio

/// Reads one microphone directly from Core Audio.
///
/// `AVAudioEngine` joins the microphone with the current output into a hidden device. With Bluetooth headphones that device
/// is rebuilt during every start, which stops the stream without an error. A plain device callback has no such second half.
final class Capture: @unchecked Sendable {
    let device: AudioDeviceID, format: AVAudioFormat
    private var proc: AudioDeviceIOProcID?
    private var watches: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []

    /// `changed` arrives on `queue` when the device disappears or changes its sample rate, already before `start`.
    init?(_ device: AudioDeviceID, queue: DispatchQueue, changed: @escaping () -> Void) {
        guard let rate = Self.rate(device), let f = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false) else { return nil }
        self.device = device; format = f
        for (s, scope) in [(kAudioDevicePropertyDeviceIsAlive, kAudioObjectPropertyScopeGlobal), (kAudioDevicePropertyStreamFormat, kAudioObjectPropertyScopeInput)] {
            var a = AudioObjectPropertyAddress(mSelector: s, mScope: scope, mElement: kAudioObjectPropertyElementMain)
            let block: AudioObjectPropertyListenerBlock = { _, _ in changed() }
            if AudioObjectAddPropertyListenerBlock(device, &a, queue, block) == noErr { watches.append((a, block)); self.queue = queue }
        }
    }
    private var queue: DispatchQueue?
    deinit { stop() }

    private static func rate(_ d: AudioDeviceID) -> Double? {
        var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamFormat, mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var f = AudioStreamBasicDescription(), n = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(d, &a, 0, nil, &n, &f) == noErr, f.mSampleRate > 0, f.mFormatFlags & kAudioFormatFlagIsFloat != 0, f.mBitsPerChannel == 32 else { return nil }
        return f.mSampleRate
    }
    /// The device is still there and still sounds the way it did when it was opened.
    var valid: Bool { Self.rate(device) == format.sampleRate }

    /// `take` runs on the audio thread and must return quickly.
    func start(_ take: @escaping (AVAudioPCMBuffer) -> Void) throws {
        let format = format
        var status = AudioDeviceCreateIOProcIDWithBlock(&proc, device, nil) { _, input, _, _, _ in
            guard let l = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)).first, let data = l.mData, l.mNumberChannels > 0 else { return }
            let stride = Int(l.mNumberChannels), frames = Int(l.mDataByteSize) / 4 / stride
            guard frames > 0, let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return }
            let from = data.assumingMemoryBound(to: Float.self), to = b.floatChannelData![0]
            for i in 0..<frames { to[i] = from[i * stride] }
            b.frameLength = AVAudioFrameCount(frames)
            take(b)
        }
        if status == noErr { status = AudioDeviceStart(device, proc) }
        guard status == noErr else { stop(); throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
    func stop() {
        if let proc { AudioDeviceStop(device, proc); AudioDeviceDestroyIOProcID(device, proc) }
        proc = nil
        for (address, block) in watches { var a = address; AudioObjectRemovePropertyListenerBlock(device, &a, queue, block) }
        watches = []
    }
}
