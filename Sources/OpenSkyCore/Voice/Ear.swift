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
    private var loudness = Loudness(), trace = VoiceTrace()
    /// Speech below this level belongs to the background and does not keep a sentence open. Use it on the queue that calls `push`.
    public var background: Double? { didSet { loudness.background = background } }
    /// dB of the room without speech.
    public var floor: Double { loudness.floor }
    public func voice(from: Double, to: Double) -> Voice? { trace.voice(from: from, to: to) }
    private var position = 0.0
    private var held: [AVAudioPCMBuffer] = [], holding = false
    /// While nobody talks to OpenSky, silence is not analysed at all. That keeps idle use near zero.
    public var dozing: Bool { get { lock.withLock { _dozing } } set { lock.withLock { _dozing = newValue } } }
    private var _dozing = false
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
        if dozing, loudness.silence > 1.5 {
            if !holding { holding = true; finalize() }
            held.append(buffer)
            // Keep the last half second, so the first syllable is never cut off.
            while held.reduce(0, { $0 + Double($1.frameLength) }) / buffer.format.sampleRate > 0.5 { held.removeFirst() }
            return
        }
        if holding { holding = false; for b in held { convert(b, conv, format, feed) }; held = [] }
        convert(buffer, conv, format, feed)
        out(.loudness(level: loudness.level, silence: loudness.silence, position: position))
    }
    private func convert(_ buffer: AVAudioPCMBuffer, _ conv: AVAudioConverter, _ format: AVAudioFormat, _ feed: AsyncStream<AnalyzerInput>.Continuation) {
        let seconds = Double(buffer.frameLength) / buffer.format.sampleRate
        position += seconds
        if let x = buffer.floatChannelData?[0] { trace.add(x, count: Int(buffer.frameLength), rate: buffer.format.sampleRate, at: position) }
        let room = AVAudioFrameCount(seconds * format.sampleRate) + 64
        guard let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: room) else { return }
        var used = false, error: NSError?
        conv.convert(to: pcm, error: &error) { _, status in
            if used { status.pointee = .noDataNow; return nil }
            used = true; status.pointee = .haveData; return buffer
        }
        if error == nil, pcm.frameLength > 0 { feed.yield(AnalyzerInput(buffer: pcm)) }
    }
    /// Asks for the final wording of everything heard up to now.
    public func finalize() { if let a = analyzer { let t = CMTime(seconds: position, preferredTimescale: 48_000); Task { try? await a.finalize(through: t) } } }
    public func stop() {
        reader?.cancel(); reader = nil
        let (a, f) = lock.withLock { () -> (SpeechAnalyzer?, AsyncStream<AnalyzerInput>.Continuation?) in let r = (analyzer, feed); analyzer = nil; feed = nil; return r }
        f?.finish()
        if let a { Task { await a.cancelAndFinishNow() } }
    }
}

/// Is something meant for the assistant? Runs on the device, before any overheard word may leave the Mac.
public enum Attention {
    static var rules: String { L("""
    Ein Mac-Assistent hört in einem Raum mit. Entscheide, ob die neue Äußerung an ihn gerichtet ist. ja: Anweisung zu Licht, Musik, Video, Apps, Timer oder Suche, eine Wissensfrage, eine Antwort auf seine letzte Frage, eine Korrektur oder Ergänzung zum letzten Auftrag, Dank oder Verabschiedung. nein: Gespräch mit Menschen, Anrede einer Person, Erzählung, Zitat, Fernsehton, Selbstgespräch, unvollständiges Fragment. Im Zweifel ja, wenn der Satz zum letzten Austausch passt. Antworte nur mit ja oder nein.
    Beispiele: „Und in München“ → ja. „Mehr davon“ → ja. „Lies mir das vor“ → ja. „Das blaue“ → ja. „Hol mal die Kinder“ → nein. „Er kommt erst morgen“ → nein. „Und was hast du heute gemacht“ → nein.
    """, """
    A Mac assistant is listening in a room. Decide whether the new utterance is addressed to it. yes: a command about lights, music, video, apps, timers or search, a knowledge question, an answer to its last question, a correction or addition to the last task, thanks or goodbye. no: talk between people, addressing a person, a story, a quote, TV sound, talking to oneself, an incomplete fragment. When in doubt yes, if it fits the last exchange. Answer only yes or no.
    Examples: "And in Boston" → yes. "More of that" → yes. "Read it to me" → yes. "The blue one" → yes. "Go get the kids" → no. "He is coming tomorrow" → no. "And what did you do today" → no.
    """) }
    /// `nil` means the local model is not available on this Mac.
    /// `strict` is for rooms where other people were already heard talking.
    public static func addressed(_ speech: String, context: String, strict: Bool = false) async -> Bool? {
        if !strict, continues(speech, context: context) { return true }
        return await OnDevice.shared.judge(rules, L("Letzter Austausch: ", "Last exchange: ") + (context.isEmpty ? L("keiner", "none") : context.clipped(400)) + "\n" + L("Neue Äußerung: ", "New utterance: ") + speech.clipped(400))
    }
    /// Follow-ups that leave little doubt: short, about the matter, and without anything people say to each other.
    /// The planner still gets the last word and can stay silent.
    static func continues(_ s: String, context: String) -> Bool {
        let w = s.words
        guard let f = w.first, w.count <= 9, !context.isEmpty else { return false }
        if w.count >= 2, w.count <= 4, TurnTaker.isPlainRefusal(s) { return true }
        // Stories and talk between people carry persons in them.
        guard Set(w).isDisjoint(with: ["ich", "du", "er", "ihr", "wir", "uns", "dich", "dir", "euch", "ihm", "ihn", "ihnen", "schatz", "mama", "papa", "oma", "opa", "gesagt", "hat", "hatte", "kinder", "i", "you", "he", "she", "we", "us", "him", "her", "they", "dad", "mom", "honey", "said"]) else { return false }
        if ["und", "and"].contains(f) { return w.count >= 2 && w.count <= 6 && !["dann", "so", "then", "tschüss"].contains(w[1]) }
        // Only verbs that belong to a Mac or a home. "Hol", "komm" and "gib" are said to people.
        let orders: Set<String> = ["mach", "mache", "schalt", "schalte", "stell", "stelle", "spiel", "spiele", "öffne", "schließ", "schließe", "schreib", "schreibe", "klick", "klicke", "scroll", "scrolle", "such", "suche", "zeig", "zeige", "lies", "erzähl", "erzähle", "erklär", "erkläre", "übersetz", "übersetze", "dimm", "dimme", "lösch", "lösche", "kopier", "kopiere", "tipp", "tippe", "wähl", "wähle", "starte", "stopp", "stoppe", "beende", "minimier", "minimiere", "erinner", "erinnere", "geh", "wechsel", "wechsle",
            "play", "open", "close", "turn", "set", "click", "scroll", "search", "show", "read", "write", "type", "start", "stop", "switch", "dim", "select", "explain", "translate"]
        if orders.contains(f) { return w.count >= 2 }
        if ["wie", "was", "wer", "wo", "wann", "warum", "wieso", "welche", "welcher", "welches", "how", "what", "who", "where", "when", "why", "which"].contains(f) { return w.count >= 3 }
        return ["alle", "beide", "wieder", "nochmal", "mehr", "weniger", "das andere", "die andere", "den anderen", "das nächste", "die nächste", "noch eins", "all", "both", "again", "more", "less", "the other one", "next one"].contains(w.joined(separator: " "))
    }
    static var steering: String { L("""
    Ein Assistent führt gerade einen Auftrag aus. Jemand sagt dabei einen Satz, der mit einem Widerspruch beginnt. Entscheide, ob der Satz den Auftrag ändert oder ob er ein Gespräch zwischen Menschen ist. ja: Der Satz nennt etwas, das statt dessen im Auftrag stehen könnte, etwa eine andere Farbe, ein anderes Gerät, einen anderen Raum, eine andere Zahl, Zeit, Person, ein anderes Thema oder eine andere Art. nein: Der Satz erzählt etwas, antwortet einem Menschen oder spricht jemanden mit Namen an.
    Auftrag: spiel Jazz. Satz: Nein, lieber Klassik. → ja
    Auftrag: wie wird das Wetter in Köln. Satz: Nein, in Bremen. → ja
    Auftrag: spiel Jazz. Satz: Nein, ich habe den Schlüssel nicht gesehen. → nein
    Auftrag: mach das Fenster zu. Satz: Nein Papa, ich bin gleich da. → nein
    """, """
    An assistant is carrying out a request. Someone says a sentence that starts with an objection. Decide whether it changes the request or is talk between people. yes: it names something that could stand in the request instead, such as another colour, device, room, number, time, person, topic or manner. no: it tells a story, answers a person or addresses someone by name.
    Request: play jazz. Sentence: No, classical please. → yes
    Request: weather in Boston. Sentence: No, in Denver. → yes
    Request: play jazz. Sentence: No, I have not seen the keys. → no
    Request: close the window. Sentence: No dad, I am coming. → no
    """) }
    /// Does an objection change the running request? `nil` means the local model is not available.
    public static func corrects(_ speech: String, request: String) async -> Bool? {
        if TurnTaker.isClearCorrection(speech) { return true }
        return await OnDevice.shared.judge(steering, L("Auftrag: ", "Request: ") + request.clipped(300) + L(". Satz: ", ". Sentence: ") + speech.clipped(300))
    }
    public static func prepare() { let r = [rules, steering]; Task { for x in r { await OnDevice.shared.prepare(x) } } }
    /// Strict fallback without the local model: only sentences that open like a command.
    public static func looksLikeCommand(_ s: String) -> Bool {
        guard let f = s.words.first, s.words.count <= 14 else { return false }
        return TurnTaker.openers.contains(f) || ["pause", "stopp", "stop", "weiter", "lauter", "leiser", "danke", "und", "nein", "heller", "dunkler", "louder", "quieter", "thanks"].contains(f) && s.words.count <= 6
    }
    /// A plain yes or no to a pending confirmation.
    /// Only a whole utterance that is nothing but a yes counts. "Mach das Licht aus" must never approve something else.
    public static func consent(_ s: String) -> Bool? {
        let w = s.words
        let refusal = !Set(w).isDisjoint(with: ["nein", "nicht", "stopp", "stop", "abbrechen", "no", "cancel", "dont", "lieber", "warte", "halt", "nee", "ne"])
        // "Das habe ich dir doch nicht gesagt, oder" is talk in the room. An answer is short or starts with the no.
        if refusal { return w.count <= 5 || ["nein", "nee", "ne", "no", "stopp", "stop", "abbrechen", "cancel"].contains(w[0]) ? false : nil }
        let core = w.filter { !["bitte", "gerne", "please", "doch", "mal"].contains($0) }.joined(separator: " ")
        return yes.contains(core) ? true : nil
    }
    private static let yes: Set<String> = ["ja", "ja ja", "jo", "jap", "ja klar", "na klar", "klar", "ja genau", "genau", "ja okay", "ja ok", "okay", "ok", "ja mach", "ja mach das", "ja mach es", "mach das", "okay mach das", "ok mach das", "ja passt", "passt", "ja senden", "ja ausführen",
        "bestätigen", "bestätige", "ich bestätige", "ja bestätigen", "yes", "yeah", "yep", "sure", "yes sure", "go ahead", "yes go ahead", "do it", "yes do it", "confirm", "yes confirm"]
    /// The Mac hears its own voice. Such echoes are dropped.
    public static func isEcho(_ heard: String, of spoken: String) -> Bool {
        let h = heard.words, s = Set(spoken.words)
        guard h.count >= 2, !s.isEmpty else { return h.count == 1 && s.contains(h[0]) }
        return Double(h.count { s.contains($0) }) / Double(h.count) >= 0.6
    }
}
