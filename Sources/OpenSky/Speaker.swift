// SPDX-License-Identifier: AGPL-3.0-or-later
import AVFoundation
import OpenSkyCore

/// Optional spoken replies with the best voice installed on this Mac. Sentences start while the answer still streams.
@MainActor final class Speaker: NSObject, AVSpeechSynthesizerDelegate {
    private let synth = AVSpeechSynthesizer()
    private var voice: AVSpeechSynthesisVoice?, said = 0, queued = 0
    private(set) var spoken = ""
    var onChange: (Bool) -> Void = { _ in }
    var isSpeaking: Bool { queued > 0 }

    override init() { super.init(); synth.delegate = self }
    private func pick() -> AVSpeechSynthesisVoice? {
        if let voice { return voice }
        let code = Settings.language == .german ? "de" : "en"
        voice = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(code) && !$0.voiceTraits.contains(.isNoveltyVoice) }
            .max { ($0.quality.rawValue, $0.identifier.contains("siri") ? 1 : 0) < ($1.quality.rawValue, $1.identifier.contains("siri") ? 1 : 0) }
        return voice
    }
    func begin() { stop(); said = 0; spoken = "" }
    /// Speaks every finished sentence of a growing text.
    func grow(_ text: String, final: Bool) {
        let plain = text.replacingOccurrences(of: "[*_`#]", with: "", options: .regularExpression)
        guard plain.count > said else { return }
        let rest = String(plain.dropFirst(said))
        var cut = rest.startIndex
        if final { cut = rest.endIndex } else if let r = rest.range(of: "[.!?:](\\s|$)", options: [.regularExpression, .backwards]), rest.distance(from: rest.startIndex, to: r.upperBound) > 12 { cut = r.upperBound }
        let part = String(rest[..<cut])
        guard !part.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        said += part.count; spoken += part
        let u = AVSpeechUtterance(string: part); u.voice = pick(); u.rate = AVSpeechUtteranceDefaultSpeechRate * 1.06; u.preUtteranceDelay = 0; u.postUtteranceDelay = 0
        queued += 1; if queued == 1 { onChange(true) }
        synth.speak(u)
    }
    func stop() { if queued > 0 { synth.stopSpeaking(at: .immediate); queued = 0; onChange(false) } }
    private func ended() { guard queued > 0 else { return }; queued -= 1; if queued == 0 { onChange(false) } }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { Task { @MainActor in self.ended() } }
}
