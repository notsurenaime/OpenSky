// SPDX-License-Identifier: AGPL-3.0-or-later
import Accelerate
import AVFoundation
import Foundation
import Speech

/// On-device speech recognition. Audio goes from the source into Apple's recogniser and nowhere else.
public final class Ear: @unchecked Sendable {
    public struct Heard: Sendable { public var text: String, final: Bool, start: Double, end: Double }
    public enum Event: Sendable { case heard(Heard), loudness(level: Double, silence: Double, position: Double), failed(String) }

    private let locale: Locale
    private let hints: [String]
    private let out: @Sendable (Event) -> Void
    private let fast: Bool
    private var analyzer: SpeechAnalyzer?
    private var feed: AsyncStream<AnalyzerInput>.Continuation?
    private var reader: Task<Void, Never>?
    private var converter: AVAudioConverter?
    private var format: AVAudioFormat?
    private var loudness = Loudness()
    private var position = 0.0
    private let lock = NSLock()

    public init(language: Language, hints: [String], fast: Bool = true, _ out: @escaping @Sendable (Event) -> Void) {
        locale = Locale(identifier: language == .german ? "de-DE" : "en-US")
        self.hints = hints
        self.fast = fast
        self.out = out
    }
    public func start(_ source: AVAudioFormat) async throws {
        let t = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: fast ? [.volatileResults, .fastResults] : [.volatileResults], attributeOptions: [.audioTimeRange])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [t]) { try await request.downloadAndInstall() }
        let a = SpeechAnalyzer(modules: [t], options: .init(priority: .userInitiated, modelRetention: .processLifetime))
        let c = AnalysisContext()
        c.contextualStrings[.general] = Array(hints.prefix(100))
        try? await a.setContext(c)
        guard let best = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [t], considering: source), let conv = AVAudioConverter(from: source, to: best) else {
            throw SkyError(L("Dieses Mikrofon liefert kein passendes Audioformat.", "This microphone has no usable audio format."))
        }
        conv.primeMethod = .none
        try await a.prepareToAnalyze(in: best)
        let (stream, feed) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(200))
        lock.withLock { converter = conv; format = best; self.feed = feed; analyzer = a }
        let out = self.out
        reader = Task.detached(priority: .userInitiated) {
            do {
                for try await r in t.results {
                    out(.heard(Heard(text: String(r.text.characters), final: r.isFinal, start: r.range.start.seconds, end: r.range.end.seconds)))
                }
                if !Task.isCancelled { out(.failed("ended")) }
            } catch { if !Task.isCancelled { out(.failed(error.localizedDescription)) } }
        }
        try await a.start(inputSequence: stream)
    }
    /// Safe to call from the audio thread.
    public func push(_ buffer: AVAudioPCMBuffer) {
        guard let conv = converter, let format, let feed else { return }
        let seconds = Double(buffer.frameLength) / buffer.format.sampleRate
        if let x = buffer.floatChannelData?[0] {
            var rms: Float = 0
            vDSP_rmsqv(x, 1, &rms, vDSP_Length(buffer.frameLength))
            loudness.add(db: 20 * log10(Double(rms) + 1e-7), seconds: seconds)
        }
        position += seconds
        let room = AVAudioFrameCount(seconds * format.sampleRate) + 64
        guard let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: room) else { return }
        var used = false, error: NSError?
        conv.convert(to: pcm, error: &error) { _, status in
            if used { status.pointee = .noDataNow; return nil }
            used = true; status.pointee = .haveData; return buffer
        }
        if error == nil, pcm.frameLength > 0 { feed.yield(AnalyzerInput(buffer: pcm)) }
        out(.loudness(level: loudness.level, silence: loudness.silence, position: position))
    }
    public func finalize() { if let a = analyzer { Task { try? await a.finalize(through: nil) } } }
    public func stop() {
        reader?.cancel(); reader = nil
        let (a, f) = lock.withLock { () -> (SpeechAnalyzer?, AsyncStream<AnalyzerInput>.Continuation?) in let r = (analyzer, feed); analyzer = nil; feed = nil; return r }
        f?.finish()
        if let a { Task { await a.cancelAndFinishNow() } }
    }
}

/// Is something meant for the assistant? Runs on the device, before any overheard word may leave the Mac.
public enum Attention {
    static let rules = """
    Ein Mac-Assistent hört in einem Raum mit. Entscheide, ob die neue Äußerung an ihn gerichtet ist. ja: Anweisung zu Licht, Musik, Video, Apps, Timer oder Suche, eine Wissensfrage, eine Antwort auf seine letzte Frage, eine Korrektur oder Ergänzung zum letzten Auftrag, Dank oder Verabschiedung. nein: Gespräch mit Menschen, Anrede einer Person, Erzählung, Zitat, Fernsehton, Selbstgespräch, unvollständiges Fragment. Antworte nur mit ja oder nein.
    """
    public static func addressed(_ speech: String, context: String) async -> Bool? {
        return await OnDevice.shared.judge(rules, "Letzter Austausch: \(context.isEmpty ? "keiner" : context.clipped(400))\nNeue Äußerung: \(speech.clipped(400))")
    }
    public static func prepare() { Task { await OnDevice.shared.prepare(rules) } }
}
