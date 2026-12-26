// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Finds the wake phrase in a transcript. Recognisers spell unusual names in many ways, so each phrase knows its look-alikes.
public struct WakeWord: Sendable, Equatable {
    public static let choices = ["OpenSky", "Sky", "Pixel", "Computer"]
    static let spellings: [String: [String]] = [
// By sound: o + p/b/f + n, then s + k + a bright vowel. "Oppen Sky", "Ofen Ski", "Oben ist Sky", "Hopen Skai".
        "OpenSky": [#"(?:(?:h?o+h?[\s-]?[pbf]{1,2}[aeiu]?n{1,2}e?|ohne)(?: ist)?|oh?)[\s,-]*s(?:k|c|g|kk|ck)(?:y|i|ie|ai|ei|ey|ye|ype|ies|ys)"#, #"open[\s-]?(?:c|sie)"#],
        // Also a TV brand, see `isBrand` and `isAboutSky`. "Ski" is a mishearing only when a comma follows.
        "Sky": [#"s[kc](?:y|ye|ai|ay|ei|ey)(?!\s+(?:"# + brand + #")\b)"#, #"ski(?=\s*,)"#, #"(?<=hey |hi |high )ski"#],
        "Pixel": ["pi(?:x|xx|cks|ks|ggs)[ae]?ll?s?"],
        "Computer": ["computer"],
    ]
    private static let brand = "sports?|go|tickets?|news|cinema|atlantic|one|q|stream|deutschland|abo|receiver|box|kunden?|bundesliga|originals?"
    private static let filler = #"(?:(?:ok|okay|also|äh|ähm|so|na|und|ja|hallo|hey|hi|high)[\s,]+)?"#
    private let expression: NSRegularExpression
    public let phrases: [String]
    public init(_ phrases: [String]) {
        let known = phrases.isEmpty ? ["OpenSky"] : phrases
        self.phrases = known
        let p = known.flatMap { Self.spellings[$0] ?? [NSRegularExpression.escapedPattern(for: $0).replacingOccurrences(of: "\\ ", with: "[\\s,-]+").replacingOccurrences(of: " ", with: "[\\s,-]+")] }.joined(separator: "|")
        // Only at the start of an utterance or right after a short filler, never in the middle of a sentence.
        expression = try! NSRegularExpression(pattern: "(?:^|[.!?]\\s+)\(Self.filler)(?:\(p))(?![\\p{L}\\p{N}])[\\s,.!?:;-]*", options: [.caseInsensitive])
    }
    /// The words after the wake phrase, or nil if it was not said.
    public func tail(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let m = expression.matches(in: t, range: NSRange(t.startIndex..., in: t)).last, let r = Range(m.range, in: t) else { return nil }
        return String(t[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// "Sky Sport zeigt …": the first word sounded like a call, the next one shows that the channel is meant.
    func isBrand(_ s: String) -> Bool { phrases.contains("Sky") && s.range(of: "^\(Self.filler)s[kc](?:y|ai|ei|ey)\\s+(?:\(Self.brand))\\b", options: [.regularExpression, .caseInsensitive]) != nil }
    /// "Sky hat die Rechte" talks about the channel. With a question mark it is a question for OpenSky after all.
    func isAboutSky(_ s: String) -> Bool { phrases.contains("Sky") && s.range(of: "^\(Self.filler)s[kc](?:y|ai|ei|ey)\\s+(?:hat|hatte|zeigt|kostet|überträgt|bringt|gehört|und|oder|has|shows|costs|and|or)\\b", options: [.regularExpression, .caseInsensitive]) != nil }
    public static func == (a: WakeWord, b: WakeWord) -> Bool { a.phrases == b.phrases }
}

/// Decides whose turn it is. Pure logic driven by transcript updates and silence, so every case can be tested.
public struct TurnTaker: Sendable {
    public enum Mode: Sendable, Equatable { case asleep, listening, open, busy }
    public enum Act: Sendable, Equatable {
        /// The wake phrase was heard. Show that OpenSky is listening.
        case wake
        case partial(String)
        /// The sentence may be over. Planning can start, acting must wait.
        case anticipate(String, named: Bool)
        case commit(String, named: Bool)
        /// Nothing followed.
        case dismiss
        /// Ask the recogniser for its final wording now.
        case finalize
    }
    public private(set) var mode: Mode = .asleep
    public var wake: WakeWord
    private var settled: [String] = [], floating = ""
    private var named = false, ignoreBefore = 0.0, spokenUntil = 0.0, opened = 0.0
    private var lastText = "", anticipated = "", asked = -1.0
    private var latest = "", latestAt = 0.0
    /// Where the name was heard, and how many words it took.
    private var call: (start: Double, words: Int)?
    /// The sentence may be about the TV channel.
    private var doubtful = false
    /// Where the words of the current utterance were heard. Stays readable after the commit.
    public private(set) var span = (from: 0.0, to: 0.0)

    public init(wake: WakeWord) { self.wake = wake }

    /// `at` is the position in the audio stream, in seconds.
    public mutating func set(_ m: Mode, at: Double) {
        if m == .listening { clear(at); named = true; opened = at }
        // Someone who starts the next sentence while the reply arrives keeps its beginning.
        else if m == .open, mode == .busy, !text.isEmpty { opened = at }
        else if m != mode, m == .asleep || m == .open || m == .busy { clear(at) }
        mode = m
    }
    private mutating func clear(_ at: Double) {
        settled = []; floating = ""; named = false; ignoreBefore = max(ignoreBefore, at)
        lastText = ""; anticipated = ""; asked = -1; opened = at; call = nil; doubtful = false
    }
    public var text: String { (settled + [floating]).filter { !$0.isEmpty }.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines) }

    public mutating func hear(_ raw: String, final: Bool, start: Double, end: Double) -> [Act] {
        // Late results for words that were already handled.
        if end <= ignoreBefore + 0.05 || (start < ignoreBefore - 0.6 && end < ignoreBefore + 0.4) { return [] }
        // Some languages deliver loose punctuation as its own segment.
        let s = Self.tidy(raw)
        // What recognisers make of a loud fan.
        if s.words == ["you"] { return [] }
        if s.isEmpty {
            // A final made of dots only: the running words are all there is.
            if final, mode != .asleep { if end >= spokenUntil - 0.1, floating.words.count >= 3 { settled.append(floating) }; floating = ""; spokenUntil = max(spokenUntil, end) }
            return []
        }
        let covers = end >= spokenUntil - 0.1
        spokenUntil = max(spokenUntil, end)
        /// Now and then the final wording collapses to a fragment. Then the running wording was right.
        func best(_ x: String) -> String { final && covers && floating.words.count >= 3 && x.words.count * 2 < floating.words.count ? floating : x }
        var acts: [Act] = []
        if let call, abs(start - call.start) < 0.3, wake.isBrand(s) { clear(end); mode = .asleep; return [.dismiss] }
        if let tail = wake.tail(([settled.last ?? ""] + [s]).filter { !$0.isEmpty }.joined(separator: " ")) ?? wake.tail(s) {
            // Everything before the wake phrase belongs to someone else.
            if !named || mode == .asleep { acts.append(.wake) }
            named = true; doubtful = wake.isAboutSky(s)
            call = (start, max(0, s.words.count - tail.words.count))
            let tail = best(Self.tidy(tail))
            settled = final ? [tail].filter { !$0.isEmpty } : []
            floating = final ? "" : tail
            if mode != .listening { mode = .listening; opened = end }
        } else if mode == .asleep {
            // "Open" and "Sky" may arrive as two segments. Keep only the latest short one.
            settled = final && s.count < 12 ? [s] : []
            return []
        } else {
            var s = s
            // The final wording may lose the name: "Oben Ski, spiel Musik" becomes "Oben ist kalt, spiel Musik".
            if let call, abs(start - call.start) < 0.3, call.words > 0, let cut = Self.drop(call.words, s) { s = cut }
            if final { settled.append(best(s)); floating = "" } else { floating = s }
        }
        let t = text
        if lastText.isEmpty, !t.isEmpty || named { span.from = call?.start ?? start }
        span.to = max(span.from, end)
        if t != lastText { lastText = t; if !t.isEmpty { acts.append(.partial(t)) } }
        return acts
    }

    /// The text after its first `n` words, or nil if nothing would be left.
    static func drop(_ n: Int, _ s: String) -> String? {
        var i = s.startIndex, left = n
        while left > 0 {
            guard let a = s[i...].firstIndex(where: { $0.isLetter || $0.isNumber }) else { return nil }
            i = s[a...].firstIndex { !($0.isLetter || $0.isNumber) } ?? s.endIndex
            left -= 1
        }
        let rest = tidy(String(s[i...]))
        return rest.isEmpty ? nil : rest
    }
    static func tidy(_ s: String) -> String {
        guard let a = s.firstIndex(where: { $0.isLetter || $0.isNumber || "\"„“€$-+".contains($0) }), s.contains(where: { $0.isLetter || $0.isNumber }) else { return "" }
        return s[a...].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Called about every 50 ms with the length of the current silence and the stream position.
    public mutating func tick(silence: Double, now: Double) -> [Act] {
        guard mode != .asleep else { return [] }
        let t = text
        if t != latest { latest = t; latestAt = now }
        // Loud music or a noisy room can hide the end of speech. When no new words arrive, the sentence is over anyway.
        let silence = max(silence, now - max(spokenUntil, latestAt) - 1)
        if t.isEmpty {
            if mode == .listening, now - max(opened, spokenUntil) > 7, silence > 1 { return [.dismiss] }
            return []
        }
        let about = doubtful && t.last != "?"
        var acts: [Act] = []
        // The recogniser works in chunks. Until its results reach the end of what was said, words may still be missing.
        let covered = spokenUntil >= now - silence - 0.1, settledText = floating.isEmpty && covered
        if silence >= 0.16, !settledText, now - asked >= 0.2 { asked = now; acts.append(.finalize) }
        if silence >= 0.2, !about, anticipated != t, covered || silence >= 0.6, Self.complete(t) || silence >= 0.6 { anticipated = t; acts.append(.anticipate(t, named: named)) }
        let wait = Self.patience(t, named: named) + (covered ? (floating.isEmpty ? 0 : 0.2) : 0.6)
        if silence >= wait {
            let n = named
            clear(max(now - silence + 0.05, spokenUntil))
            if about { mode = .asleep; return [.dismiss] }
            acts.append(.commit(t, named: n))
        }
        return acts
    }

    /// Words after which nobody ends a sentence.
    static let hanging: Set<String> = ["und", "oder", "aber", "dann", "die", "der", "den", "dem", "das", "ein", "eine", "einen", "einem", "einer", "mein", "meine", "meinen", "im", "in", "am", "auf", "mit", "von", "vom", "für", "zu", "zum", "zur", "nach", "bei", "über", "unter", "wie", "was", "wenn", "dass", "weil", "ich", "ob", "bitte", "äh", "ähm", "mal", "noch", "etwas", "so", "sehr", "prozent und",
        "and", "or", "but", "then", "the", "a", "an", "my", "to", "of", "with", "for", "from", "on", "at", "if", "that", "because", "please", "um", "uh"]
    /// Verbs that need an object, when they stand alone at the start.
    static let openers: Set<String> = ["mach", "mache", "stell", "stelle", "spiel", "spiele", "schalt", "schalte", "öffne", "such", "suche", "zeig", "zeige", "erinner", "erinnere", "kannst", "könntest", "setz", "dreh", "play", "open", "set", "turn", "show", "find", "search", "remind"]
    static func complete(_ s: String) -> Bool {
        let w = s.words
        guard let last = w.last else { return false }
        if hanging.contains(last) { return false }
        if w.count <= 2, let f = w.first, openers.contains(f), !["an", "aus", "auf", "weiter", "lauter", "leiser", "ab", "on", "off"].contains(last) { return w.count == 2 }
        return true
    }
    static func patience(_ s: String, named: Bool) -> Double {
        let w = s.words
        if !complete(s) { return 1.5 }
        if s.last == "?" || s.last == "!" { return 0.42 }
        // A lone word is often the start of something longer, except for clear one-word commands.
        if w.count == 1 { return ["pause", "stopp", "stop", "weiter", "lauter", "leiser", "ja", "nein", "genau", "danke", "abbrechen", "resume", "next", "yes", "no", "louder", "quieter"].contains(w[0]) ? 0.4 : 0.8 }
        return s.last == "." ? 0.46 : 0.58
    }

    /// Said alone while something is running, these stop it at once, without asking a model.
    public static func isStop(_ s: String) -> Bool {
        let w = s.words.filter { !["bitte", "sofort", "please", "jetzt"].contains($0) }
        return w.count <= 2 && !w.isEmpty && ["stopp", "stop", "halt", "abbrechen", "abbruch", "cancel", "aufhören", "warte", "wait", "stopp stopp", "stop stop", "halt stopp", "stock", "stob", "stopf", "hör auf", "moment stopp", "nein stopp"].contains(w.joined(separator: " "))
    }
}

extension TurnTaker {
    /// "Nein, das grüne": changes what is being done right now. Whether it was meant for OpenSky is checked separately.
    public static func isCorrection(_ s: String) -> Bool {
        var w = s.words[...]
        while let f = w.first, ["ach", "äh", "ähm", "oh", "uh", "um"].contains(f) { w = w.dropFirst() }
        guard w.count >= 2, w.count <= 14, let f = w.first else { return false }
        if ["nein", "nee", "nicht", "quatsch", "falsch", "sondern", "stattdessen", "lieber", "besser", "doch", "no", "nope", "not", "actually", "instead", "sorry"].contains(f) { return true }
        return ["ich meinte", "ich meine", "i meant", "i mean", "warte nein", "wait no"].contains(w.prefix(2).joined(separator: " "))
    }
    /// "Nein, ich meinte …" and "Nein, lieber …" leave no doubt, unless a person is addressed or nothing is named.
    static func isClearCorrection(_ s: String) -> Bool {
        guard isCorrection(s), !isPlainRefusal(s) else { return false }
        let w = s.words.prefix(5).joined(separator: " ")
        return w.range(of: #"^(?:(?:ach|nein|nee|sorry|quatsch|no|oh|wait|warte) ){0,2}(?:ich meinte|i meant|lieber|stattdessen|sondern|instead)\b"#, options: .regularExpression) != nil
    }
    /// A refusal that names nothing else, e.g. "nein, lieber doch nicht".
    public static func isPlainRefusal(_ s: String) -> Bool {
        s.words.allSatisfy { ["nein", "nee", "ne", "nicht", "lieber", "doch", "bitte", "danke", "mach", "das", "es", "jetzt", "abbrechen", "stopp", "stop", "halt", "warte", "ja", "ach", "gar", "no", "dont", "don", "t", "do", "it", "please", "thanks", "cancel", "not", "now"].contains($0) }
    }
    /// "Hör auf zuzuhören" and everything else that sends OpenSky away.
    public enum Dismissal: Sendable {
        /// The conversation is over. The name still works.
        case pause
        /// The microphone goes off until the person switches it on again.
        case off
    }
    public static func dismissal(_ s: String) -> Dismissal? {
        let filler: Set<String> = ["bitte", "jetzt", "mal", "endlich", "sofort", "okay", "ok", "sky", "opensky", "danke", "einfach", "doch", "auch", "gerade", "grad", "erstmal", "please", "now", "just"]
        let w = s.words.filter { !filler.contains($0) }
        guard !w.isEmpty, w.count <= 9 else { return nil }
        let t = w.joined(separator: " ")
        func has(_ p: String) -> Bool { t.range(of: "^(?:\(p))$", options: .regularExpression) != nil }
        if has("(?:mach|mache|schalt|schalte|stell|stelle) (?:das |dein |dir das )?mikro(?:fon|phon)? (?:aus|ab|stumm)|(?:das |dein )?mikro(?:fon|phon)? (?:aus|ab|stumm)|(?:schalt|schalte|stell|stelle|mach) dich (?:stumm|aus|ab)|hör(?:e)? (?:komplett|ganz|vollständig|gar) (?:nicht mehr zu|auf (?:zuzuhören|zu zuhören|zu hören|mitzuhören))|(?:turn|switch) (?:off )?(?:your |the )?(?:microphone|mic)(?: off)?|mute yourself|stop listening (?:completely|entirely)") { return .off }
        if has("(?:du (?:kannst|sollst|musst|darfst) )?(?:hör|höre|hörst)? ?(?:auf|aufhören|stopp|stop) (?:mir |uns )?(?:zuzuhören|zu zuhören|zu hören|mitzuhören|zu lauschen|zuhören)|hör(?:e)? (?:mir |uns )?(?:nicht|nich|nimmer)(?: mehr)? (?:zu|mit|hin)|hör(?:e)? weg|(?:du (?:brauchst|musst|sollst) )?(?:mir |uns )?nicht(?: mehr)? (?:zuhören|mithören|hinhören|zuzuhören)|zuhören (?:beenden|aus|stoppen|aufhören)|(?:geh |leg dich )(?:wieder )?schlafen|schlaf (?:weiter|gut|ein)|lass (?:mich|uns) in ruhe|sei (?:still|ruhig|leise)|ruhe|halt (?:die klappe|den mund|die fresse)|klappe|schnauze") { return .pause }
        if has("(?:das |es )?(?:war|ist|galt) nicht (?:für|an) dich(?: gemeint| gerichtet)?|nicht du|du (?:warst|bist) nicht gemeint|(?:ich )?(?:rede|spreche|red|sprech|habe|hab|meine|meinte) (?:gar )?nicht (?:mit )?(?:dir|dich)(?: geredet| gesprochen| gemeint)?|dich (?:habe|hab|meine|meinte) ich nicht(?: gemeint)?|schon gut|vergiss es") { return .pause }
        if has("(?:stop|quit|dont|don t|do not) listen(?:ing)?(?: to (?:me|us))?|go (?:back )?to sleep|(?:be )?quiet|shut up|not you|(?:that )?(?:was not|wasn t|wasnt) (?:meant )?for you|i (?:m not|am not|was not|wasn t|wasnt) talking to you|leave (?:me|us) alone|never ?mind|forget it") { return .pause }
        return nil
    }
    /// Said after a click, while the microphone is switched off.
    public static func wantsListening(_ s: String) -> Bool {
        let t = s.words.filter { !["bitte", "jetzt", "mal", "please", "sky", "opensky"].contains($0) }.joined(separator: " ")
        return t.range(of: "^(?:hör(?:e)? (?:mir |uns )?wieder (?:zu|mit)|wieder zuhören|(?:(?:mach|schalt|schalte|stell) )?(?:das |dein )?mikro(?:fon|phon)? (?:wieder )?(?:an|ein)|start listening(?: again)?|listen again)$", options: .regularExpression) != nil
    }
    /// What a person says to test OpenSky.
    public enum Test: Sendable, Equatable { case start, stop, wrong(String) }
    /// "Fehler, falsches Lied" only means a mark while a test runs. Otherwise it is an ordinary sentence.
    public static func test(_ s: String, running: Bool) -> Test? {
        let w = s.words.filter { !["sky", "opensky", "bitte", "jetzt", "mal", "okay", "ok", "den", "the", "please"].contains($0) }, t = w.joined(separator: " ")
        func has(_ p: String) -> Bool { t.range(of: "^(?:\(p))$", options: .regularExpression) != nil }
        let mode = "(?:test ?modus|test ?mode)"
        // Recognisers like to write "starrte".
        if has("(?:sta\\w{1,5}|beginn|beginne|mach|schalt|schalte|aktivier|aktiviere|turn on) \(mode)(?: an| ein)?|\(mode) (?:an|ein|sta\\w{1,5}|on)|test starten") { return .start }
        if has("(?:beende|stopp|stoppe|stop|mach|schalt|schalte|end|turn off) \(mode)(?: aus| ab)?|\(mode) (?:aus|beenden|stoppen|ende|off)|test beenden") { return .stop }
        guard running else { return nil }
        if has("das war (?:falsch|ein fehler|nicht richtig)|(?:markier|markiere|merk|merke|notier|notiere)(?: dir)?(?: das)?(?: als)?(?: einen)? fehler|that was (?:wrong|a mistake)") { return .wrong("") }
        if let f = w.first, ["fehler", "mistake"].contains(f) { return .wrong(w.dropFirst().joined(separator: " ")) }
        return nil
    }
    /// A goodbye ends the conversation locally.
    public static func isFarewell(_ s: String) -> Bool {
        let w = s.words.filter { !["pixel", "opensky", "sky", "okay", "ok", "gut", "alles", "klar", "super", "dir", "erstmal", "so"].contains($0) }.joined(separator: " ").replacingOccurrences(of: "das war s", with: "das wars")
        return ["danke", "vielen dank", "danke das wars", "danke das war", "das wars", "das war alles", "danke das war alles", "nein danke", "tschüss", "danke tschüss", "bis später", "thanks", "thank you", "thats all", "that s all", "thanks that s all", "no thanks", "bye", "goodbye"].contains(w)
    }
}

/// Tracks speech against an adapting noise floor.
///
/// The floor is the quietest moment of the last three seconds. Speech always has short gaps, a fan has none,
/// so the floor finds steady noise within seconds and is not pulled up by long sentences.
public struct Loudness: Sendable {
    public private(set) var silence = 0.0
    public private(set) var level = 0.0
    /// Speech quieter than this comes from someone further away.
    public var background: Double?
    /// dB of the room without speech.
    public private(set) var floor = -75.0
    private var minima = [Double](repeating: -52, count: 6), lowest = 0.0, filled = 0.0, smooth: Double?
    public init() {}
    /// `db` is the RMS level of a block that lasts `seconds`.
    public mutating func add(db: Double, seconds: Double) {
        let d = max(-90, min(0, db))
        // Single blocks of noise jump up and down, their short average does not.
        let k = min(1, seconds / 0.09), e = smooth.map { $0 + (d - $0) * k } ?? d
        smooth = e
        lowest = min(lowest, e); filled += seconds
        floor = max(-75, min(-20, min(lowest, minima.min() ?? 0)))
        if filled >= 0.5 { minima.removeFirst(); minima.append(lowest); lowest = 0; filled = 0 }
        let above = d - floor
        if above > 9, d > -58, d > background ?? -90 { silence = 0 } else { silence += seconds }
        let target = max(0, min(1, (above - 5) / 28))
        level += (target - level) * (target > level ? 0.6 : 0.25)
    }
}
