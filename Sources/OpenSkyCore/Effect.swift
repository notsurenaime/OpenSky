// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import Foundation

/// Judges whether a step did what it was meant to do. A clock that ticks elsewhere in the window proves nothing.
enum Effect: Equatable {
    /// The control itself reports the wanted state.
    case confirmed
    /// Something that matters changed, but the control cannot say what.
    case changed
    /// Nothing that belongs to this step is visible.
    case missing(String)

    var word: String { switch self { case .confirmed: "confirmed"; case .changed: "changed"; case .missing: "missing" } }
    var counts: Bool { if case .missing = self { false } else { true } }

    static func spot(_ n: UINode) -> String { "\(n.role)@\(Int(n.frame.midX / 6)),\(Int(n.frame.midY / 6))" }
    private static func content(_ n: UINode) -> String { "\(n.role)|\(n.label)|\(n.value)|\(n.selected)|\(n.enabled)|\(n.page)" }
    private static func plain(_ s: String) -> String { s.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    /// What appeared or disappeared between two snapshots.
    static func difference(_ a: UISnapshot, _ b: UISnapshot) -> [UINode] {
        var count: [String: Int] = [:]
        for n in a.nodes { count[content(n), default: 0] += 1 }
        var out: [UINode] = []
        for n in b.nodes { let k = content(n); if let c = count[k], c > 0 { count[k] = c - 1 } else { out.append(n) } }
        for n in a.nodes.reversed() { let k = content(n); if let c = count[k], c > 0 { count[k] = c - 1; out.append(n) } }
        return out
    }
    /// Places that changed before anything was done: clocks, counters, videos.
    static func restless(_ a: UISnapshot, _ b: UISnapshot) -> Set<String> {
        guard a.place == b.place, a.url == b.url else { return [] }
        return Set(difference(a, b).map(spot))
    }

    static func judge(_ step: ScreenTool.Step, _ target: UINode?, before: UISnapshot, after: UISnapshot, restless: Set<String> = []) -> Effect {
        let elsewhere = before.place != after.place || before.url != after.url || before.window != after.window
        let now = target.flatMap { after.same(as: $0) }
        let incomplete = before.partial || after.partial
        switch step {
        case .wait: return .changed
        case .press, .double, .context, .menu:
            if let t = target, ["checkbox", "switch"].contains(t.role) {
                guard let n = now, before.place == after.place, before.url == after.url else {
                    return .missing("switch state is no longer visible")
                }
                return n.selected != t.selected ? .confirmed : .missing("switch state unchanged")
            }
            if elsewhere && !incomplete { return .confirmed }
            if let t = target, let n = now {
                if ["radio", "tab"].contains(t.role), n.selected { return .confirmed }
                if t.isField, n.focused { return .confirmed }
            }
        case .write(_, let text, let submit):
            if submit, elsewhere, !incomplete { return .confirmed }
            if !submit, now == nil || before.place != after.place || before.url != after.url {
                return .missing("the original field is no longer visible")
            }
            if let n = now, n.role == "slider", let want = Double(text.replacingOccurrences(of: ",", with: ".")) {
                let is_ = Double(n.value.split(separator: " ").first ?? "") ?? .nan
                return abs(is_ - want) <= max(0.02, abs(want) * 0.03) ? .confirmed : .missing("\"\(n.label.clipped(60))\" stands at \(n.value)")
            }
            if !submit, let n = now {
                return plain(n.value) == plain(text) ? .confirmed : .missing("the field \"\(n.label.clipped(60))\" contains \"\(n.value.clipped(80))\"")
            }
        case .scroll(_, let lines):
            // The same thing in another place shows how far and in which direction the content moved.
            var seen: [String: [UINode]] = [:]
            for n in before.nodes { seen[content(n), default: []].append(n) }
            var right = 0, wrong = 0
            for n in after.nodes {
                guard let o = seen[content(n)], o.count == 1 else { continue }
                let d = n.frame.minY - o[0].frame.minY
                if abs(d) >= 2 { (d > 0) == (lines > 0) ? (right += 1) : (wrong += 1) }
            }
            if right > wrong { return .confirmed }
            if !incomplete, right + wrong == 0, difference(before, after).filter({ !restless.contains(spot($0)) }).count >= 3 { return .changed }
            return .missing("nothing moved, this may be the end")
        case .key: if elsewhere && !incomplete { return .confirmed }
        }
        guard !incomplete else { return .missing("only a partial view is available") }
        let new = difference(before, after).filter { !restless.contains(spot($0)) }
        let near = target.map { t in new.filter { n in
            let dx = max(0, max(n.frame.minX - t.frame.maxX, t.frame.minX - n.frame.maxX)), dy = max(0, max(n.frame.minY - t.frame.maxY, t.frame.minY - n.frame.maxY))
            return hypot(dx, dy) < 160
        } } ?? []
        let changedControls = new.filter { $0.interactive && $0.role != "slider" }
        if !near.isEmpty || (target == nil && !changedControls.isEmpty) ||
            changedControls.contains(where: { $0.role == "menuitem" }) || (new.count >= 3 && !changedControls.isEmpty) {
            return .changed
        }
        // Moving the focus is what Tab and the arrows are for.
        if case .key = step, before.nodes.first(where: \.focused).map(spot) != after.nodes.first(where: \.focused).map(spot) { return .changed }
        return .missing(new.isEmpty ? "nothing visible changed" : "only something unrelated changed")
    }
}
