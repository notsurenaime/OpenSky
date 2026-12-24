// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Remembers which call a sentence led to, so the next time it runs at once, for free and without a network.
///
/// This is not a phrase list. Every entry was planned by the model first, succeeded, and does not depend on time,
/// screen or earlier conversation. A correction right after a command removes its entry.
public actor PlanCache {
    struct Entry: Codable, Sendable { var calls: [ToolCall]; var used: Date; var hits: Int; var world: String }
    private var entries: [String: Entry]
    private let url: URL?
    private var last: (key: String, at: Date)?
    public init(url: URL? = Paths.support.appendingPathComponent("plans.json")) {
        self.url = url
        entries = url.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }
    /// Words that point at something outside the sentence.
    static let pointing: Set<String> = ["das", "die", "der", "den", "ihm", "ihr", "denen", "dies", "diese", "dieser", "dieses", "diesen", "es", "sie", "ihn", "dort", "da", "hier", "auch", "nochmal", "wieder", "andere", "anderen", "anderes", "zweite", "zweiten", "erste", "ersten", "nochmals", "selbe", "gleiche", "stattdessen", "doch", "heute", "morgen", "gestern", "gerade", "eben", "vorhin", "später", "nachher", "abend", "uhr", "aktuelle", "aktuellen", "today", "tomorrow", "yesterday", "tonight", "now", "current", "later", "it", "that", "this", "these", "those", "them", "there", "here", "again", "too", "also", "other", "same", "instead", "one"]

    public static func key(_ s: String) -> String { s.words.filter { !["bitte", "mal", "please", "kurz", "eben", "einfach"].contains($0) }.joined(separator: " ") }
    static func selfContained(_ s: String) -> Bool {
        let w = s.words
        for (i, x) in w.enumerated() where pointing.contains(x) {
            // "das Licht" is an article, "mach das aus" is not.
            if ["das", "die", "der", "den"].contains(x), i + 1 < w.count, !["an", "aus", "auf", "zu", "lauter", "leiser", "weiter", "heller", "dunkler", "bitte", "mal", "jetzt", "wieder"].contains(w[i + 1]) { continue }
            return false
        }
        return w.count >= 1 && w.count <= 14
    }
    static let mediaWords: Set<String> = ["musik", "lied", "song", "titel", "track", "music", "playlist", "video", "film", "fernseher", "fernsehen", "tv", "sender", "popout", "popover", "radio", "mac", "system", "computer", "lautstärke", "volume"]
    /// Calls whose meaning depends on what is playing or which app is in front are only kept when the sentence names the target.
    static func bound(_ c: ToolCall, _ sentence: String) -> Bool {
        let w = Set(sentence.words), a = c.args, action = a["action"].string ?? ""
        switch c.name {
        case "music", "video": return a["query"].string?.isEmpty == false || !w.isDisjoint(with: mediaWords)
        case "mac" where action.hasPrefix("volume") || action.hasSuffix("mute"): return !w.isDisjoint(with: ["mac", "system", "computer"])
        case "mac" where ["quit_app", "hide_app"].contains(action): return !(a["app"].string ?? "").isEmpty && sentence.folded.contains((a["app"].string ?? "").folded)
        case "mac" where action == "window": return false
        default: return true
        }
    }
    public func lookup(_ s: String, world: String) -> [ToolCall]? {
        let k = Self.key(s)
        guard Self.selfContained(s), let e = entries[k], e.world == world, e.used.timeIntervalSinceNow > -45 * 86400 else { return nil }
        entries[k]?.used = Date(); entries[k]?.hits += 1
        last = (k, Date())
        return e.calls
    }
    public func store(_ s: String, _ calls: [ToolCall], world: String) {
        let k = Self.key(s)
        guard Self.selfContained(s), !k.isEmpty else { return }
        entries[k] = Entry(calls: calls, used: Date(), hits: 0, world: world)
        last = (k, Date())
        if entries.count > 400 { for (k, _) in entries.sorted(by: { $0.value.used < $1.value.used }).prefix(80) { entries[k] = nil } }
        save()
    }
    /// The person changed their mind right after a command, so the plan behind it may have been wrong.
    public func forgetLast(within seconds: Double = 20) {
        if let last, last.at.timeIntervalSinceNow > -seconds { entries[last.key] = nil; save() }
        last = nil
    }
    public func remove(_ s: String) { entries[Self.key(s)] = nil; save() }
    public func clear() { entries = [:]; save() }
    public var count: Int { entries.count }
    private func save() { if let url, let d = try? JSONEncoder().encode(entries) { try? Paths.write(d, to: url) } }
}
