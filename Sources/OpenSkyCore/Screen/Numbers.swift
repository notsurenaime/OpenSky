// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import Foundation

/// "Zeig Nummern", then "Klick 7". Understood on the Mac, without a model.
public enum NumberCommand: Sendable, Equatable {
    case show, hide, pick(Int)

    static let limit = 48
    private static let spelled: [String: Int] = {
        var m = ["ein": 1, "eins": 1, "zwo": 2]
        for l in ["de_DE", "en_US"] {
            let f = NumberFormatter(); f.numberStyle = .spellOut; f.locale = Locale(identifier: l)
            for i in 1...99 { if let s = f.string(from: NSNumber(value: i)) { m[s.replacingOccurrences(of: "\u{AD}", with: "").words.joined()] = i } }
        }
        return m
    }()
    private static let verbs: Set<String> = ["klick", "klicke", "klicken", "drück", "drücke", "drücken", "tipp", "tippe", "wähl", "wähle", "nimm", "öffne", "click", "press", "tap", "choose", "pick", "select", "open", "take"]
    private static let filler: Set<String> = ["bitte", "mal", "auf", "die", "den", "das", "der", "nummer", "zahl", "please", "on", "the", "number", "an", "okay", "ok", "also"]

    /// `visible`: numbers are on the screen now. Only then does a bare number mean anything.
    public init?(_ s: String, visible: Bool) {
        let w = s.words
        guard !w.isEmpty, w.count <= 7 else { return nil }
        let set = Set(w)
        if !set.isDisjoint(with: ["nummern", "numbers"]) {
            // "Zeig mir die Nummern von Anna" is about something else.
            let known: Set<String> = ["nummern", "numbers", "zeig", "zeige", "zeigen", "blende", "blend", "mach", "mir", "mal", "die", "alle", "bitte", "an", "ein", "aus", "weg", "anzeigen", "einblenden", "ausblenden", "auf", "dem", "bildschirm",
                                      "show", "hide", "me", "the", "please", "on", "off", "screen", "wieder", "away", "all"]
            guard set.isSubset(of: known) else { return nil }
            if !set.isDisjoint(with: ["aus", "weg", "ausblenden", "hide", "off", "away"]) { self = .hide; return }
            if !set.isDisjoint(with: ["zeig", "zeige", "zeigen", "anzeigen", "einblenden", "blende", "blend", "an", "ein", "show", "on"]) || w.count == 1 { self = .show; return }
            return nil
        }
        guard visible else { return nil }
        let rest = w.filter { !Self.verbs.contains($0) && !Self.filler.contains($0) }.joined()
        guard let n = Int(rest) ?? Self.spelled[rest], (1...99).contains(n) else { return nil }
        self = .pick(n)
    }
}

extension ScreenTool {
    /// The controls worth a number, in reading order. Badges that would overlap are left out.
    static func worthNumbering(_ s: UISnapshot) -> [UINode] {
        var chosen: [UINode] = []
        func badge(_ n: UINode) -> CGRect { CGRect(x: n.frame.minX - 4, y: n.frame.minY - 4, width: 26, height: 20) }
        let all = s.nodes.filter { $0.interactive && $0.enabled && !$0.secure && !$0.frame.isEmpty && !($0.label.isEmpty && !$0.isField) }
        // The page itself first, then the toolbar around it. Rows come last because they contain the other controls.
        for n in all.filter({ $0.page && $0.role != "row" }) + all.filter({ !$0.page && $0.role != "row" }) + all.filter({ $0.role == "row" }) {
            guard chosen.count < NumberCommand.limit else { break }
            if !chosen.contains(where: { badge($0).intersects(badge(n)) }) { chosen.append(n) }
        }
        return chosen.sorted { a, b in abs(a.frame.minY - b.frame.minY) > 10 ? a.frame.minY < b.frame.minY : a.frame.minX < b.frame.minX }
    }
    /// Looks at the front window and returns what can be chosen by number.
    public func numbered() async throws -> [UINode] {
        _ = try await run(["action": "look"], ToolContext())
        guard let (_, s) = await memory.last else { return [] }
        return Self.worthNumbering(s)
    }
    /// Presses one of them, with the same checks as every other click.
    public func pick(_ n: UINode, _ x: ToolContext) async throws -> Reply {
        guard let (_, state) = await memory.last, state.node(n.id) == n else {
            return Reply(.answer, L("Die Nummern haben sich geändert. Bitte neu anzeigen.", "The numbers changed. Show them again."))
        }
        let r = try await run(["action": "act", "steps": [["do": "press", "id": .int(n.id)]], "last": true], x)
        let name = n.label.isEmpty ? L("Feld", "Field") : n.label.clipped(60)
        if r.final { return Reply(.done, name) }
        if r.text.hasPrefix("The front app is now") { return Reply(.done, name) }
        if r.text.hasPrefix("Step 1 not done") { return Reply(.answer, L("Das Fenster hat sich geändert. Sag noch einmal „Zeig Nummern“.", "The window changed. Say “show numbers” again.")) }
        return Reply(.answer, L("Ich habe „\(name)“ geklickt, sehe aber keine Wirkung.", "I clicked “\(name)” but see no effect."))
    }
}
