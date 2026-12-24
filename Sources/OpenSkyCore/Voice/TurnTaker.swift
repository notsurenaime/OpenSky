// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Finds the wake phrase in a transcript. Recognisers spell unusual names in many ways, so each phrase knows its look-alikes.
public struct WakeWord: Sendable, Equatable {
    public static let choices = ["OpenSky", "Pixel", "Computer"]
    static let spellings: [String: [String]] = [
        "OpenSky": ["(?:open|oben|offen|opan|oh pen|ohpen|ohne|oh|o|hopen)[\\s,-]*(?:sky|skai|scai|ski|skype|skye|skies)"],
        "Pixel": ["(?:pixel|pixell|picksel|pixl|pixels)"],
        "Computer": ["computer"],
    ]
    private let expression: NSRegularExpression
    public let phrases: [String]
    public init(_ phrases: [String]) {
        let known = phrases.isEmpty ? ["OpenSky"] : phrases
        self.phrases = known
        let p = known.flatMap { Self.spellings[$0] ?? [NSRegularExpression.escapedPattern(for: $0).replacingOccurrences(of: "\\ ", with: "[\\s,-]+").replacingOccurrences(of: " ", with: "[\\s,-]+")] }.joined(separator: "|")
        // Only at the start of an utterance or right after a short filler, never in the middle of a sentence.
        expression = try! NSRegularExpression(pattern: "(?:^|[.!?]\\s+)(?:(?:ok|okay|also|äh|ähm|so|na|und|ja|hallo)[\\s,]+)?(?:\(p))(?![\\p{L}\\p{N}])[\\s,.!?:;-]*", options: [.caseInsensitive])
    }
    /// The words after the wake phrase, or nil if it was not said.
    public func tail(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let m = expression.matches(in: t, range: NSRange(t.startIndex..., in: t)).last, let r = Range(m.range, in: t) else { return nil }
        return String(t[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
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

    public init(wake: WakeWord) { self.wake = wake }

    /// `at` is the position in the audio stream, in seconds.
    public mutating func set(_ m: Mode, at: Double) {
        if m == .listening { clear(at); named = true; opened = at }
        else if m != mode, m == .asleep || m == .open || m == .busy { clear(at) }
        mode = m
    }
    private mutating func clear(_ at: Double) {
        settled = []; floating = ""; named = false; ignoreBefore = max(ignoreBefore, at)
        lastText = ""; anticipated = ""; asked = -1; opened = at
    }
    public var text: String { (settled + [floating]).filter { !$0.isEmpty }.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines) }

    public mutating func hear(_ raw: String, final: Bool, start: Double, end: Double) -> [Act] {
        // Late results for words that were already handled.
        if end <= ignoreBefore + 0.05 || (start < ignoreBefore - 0.6 && end < ignoreBefore + 0.4) { return [] }
        // Some languages deliver loose punctuation as its own segment.
        let s = Self.tidy(raw)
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
        if let tail = wake.tail(([settled.last ?? ""] + [s]).filter { !$0.isEmpty }.joined(separator: " ")) ?? wake.tail(s) {
            // Everything before the wake phrase belongs to someone else.
            if !named || mode == .asleep { acts.append(.wake) }
            named = true
            let tail = best(Self.tidy(tail))
            settled = final ? [tail].filter { !$0.isEmpty } : []
            floating = final ? "" : tail
            if mode != .listening { mode = .listening; opened = end }
        } else if mode == .asleep {
            // "Open" and "Sky" may arrive as two segments. Keep only the latest short one.
            settled = final && s.count < 12 ? [s] : []
            return []
        } else if final { settled.append(best(s)); floating = "" } else { floating = s }
        let t = text
        if t != lastText { lastText = t; if !t.isEmpty { acts.append(.partial(t)) } }
        return acts
    }

    static func tidy(_ s: String) -> String {
        guard let a = s.firstIndex(where: { $0.isLetter || $0.isNumber || "\"„“€$-+".contains($0) }), s.contains(where: { $0.isLetter || $0.isNumber }) else { return "" }
        return s[a...].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Called about every 50 ms with the length of the current silence and the stream position.
    public mutating func tick(silence: Double, now: Double) -> [Act] {
        guard mode != .asleep else { return [] }
        let t = text
        if t.isEmpty {
            if mode == .listening, now - max(opened, spokenUntil) > 7, silence > 1 { return [.dismiss] }
            return []
        }
        var acts: [Act] = []
        // The recogniser works in chunks. Until its results reach the end of what was said, words may still be missing.
        let covered = spokenUntil >= now - silence - 0.1, settledText = floating.isEmpty && covered
        if silence >= 0.16, !settledText, now - asked >= 0.2 { asked = now; acts.append(.finalize) }
        if silence >= 0.2, anticipated != t, covered || silence >= 0.6, Self.complete(t) || silence >= 0.6 { anticipated = t; acts.append(.anticipate(t, named: named)) }
        let wait = Self.patience(t, named: named) + (covered ? (floating.isEmpty ? 0 : 0.2) : 0.6)
        if silence >= wait {
            let n = named
            clear(max(now - silence + 0.05, spokenUntil))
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
    /// A goodbye ends the conversation locally.
    public static func isFarewell(_ s: String) -> Bool {
        let w = s.words.filter { !["pixel", "opensky", "okay", "ok", "gut", "alles", "klar", "super", "dir", "erstmal", "so"].contains($0) }.joined(separator: " ").replacingOccurrences(of: "das war s", with: "das wars")
        return ["danke", "vielen dank", "danke das wars", "danke das war", "das wars", "das war alles", "danke das war alles", "nein danke", "tschüss", "danke tschüss", "bis später", "thanks", "thank you", "thats all", "that s all", "thanks that s all", "no thanks", "bye", "goodbye"].contains(w)
    }
}

/// Tracks speech against an adapting noise floor.
public struct Loudness: Sendable {
    public private(set) var silence = 0.0
    public private(set) var level = 0.0
    private var floor = -52.0
    public init() {}
    /// `db` is the RMS level of a block that lasts `seconds`.
    public mutating func add(db: Double, seconds: Double) {
        let d = max(-90, min(0, db))
        // The floor follows quiet quickly and noise slowly.
        floor += (d - floor) * (d < floor ? 0.25 : min(0.04, seconds * 0.12))
        floor = max(-75, min(-24, floor))
        let above = d - floor
        if above > 9, d > -58 { silence = 0 } else { silence += seconds }
        let target = max(0, min(1, (above - 5) / 28))
        level += (target - level) * (target > level ? 0.6 : 0.25)
    }
}
