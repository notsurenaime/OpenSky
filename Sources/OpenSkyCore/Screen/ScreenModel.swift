// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import Foundation

/// One visible control or text, reduced to what a planner needs.
public struct UINode: Sendable, Hashable {
    public var id: Int
    public var role: String
    public var label: String
    public var value: String
    public var frame: CGRect
    public var actions: Set<String>
    public var enabled = true, focused = false, secure = false, selected = false
    // Never sent to the model. Distinguishes controls with identical visible labels.
    var identifier = ""
    var confidence: Float = 1
    public var page = false
    public init(id: Int, role: String, label: String, value: String = "", frame: CGRect = .zero, actions: Set<String> = [], enabled: Bool = true,
                focused: Bool = false, secure: Bool = false, selected: Bool = false, page: Bool = false) {
        self.id = id; self.role = role; self.label = label; self.value = value; self.frame = frame; self.actions = actions
        self.enabled = enabled; self.focused = focused; self.secure = secure; self.selected = selected; self.page = page
    }
    public var center: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }
    public var interactive: Bool { !actions.isEmpty || Self.fields.contains(role) }
    static let fields: Set<String> = ["field", "search", "textarea", "combo"]
    var isField: Bool { Self.fields.contains(role) }
}

public struct UISnapshot: Sendable, Equatable {
    public var app: String, window: String, url: String
    public var nodes: [UINode]
    /// Which window this is. Titles change, this does not. 0 means unknown.
    var partial = false
    public var place = 0
    public init(app: String, window: String = "", url: String = "", nodes: [UINode], place: Int = 0) { self.app = app; self.window = window; self.url = url; self.nodes = nodes; self.place = place }

    public func node(_ id: Int) -> UINode? { nodes.first { $0.id == id } }
    var signature: Int { signature(near: nil, controlsOnly: false) }

    // A ticker elsewhere must not restart settling after every read.
    func signature(near target: UINode?, controlsOnly: Bool) -> Int {
        var h = Hasher()
        h.combine(place); h.combine(window); h.combine(url); h.combine(partial)
        let area = target?.frame.insetBy(dx: -160, dy: -160)
        for n in nodes where !controlsOnly || n.interactive || area?.intersects(n.frame) == true {
            h.combine(n.role); h.combine(n.label); h.combine(n.value)
            h.combine(n.selected); h.combine(n.enabled); h.combine(n.focused)
        }
        return h.finalize()
    }

    /// Text form for the planner. Page content comes first because that is what people talk about.
    public func render(limit: Int = 7000, texts: Bool = true) -> String {
        var lines = ["APP \(app)" + (window.isEmpty ? "" : " · WINDOW \(window.clipped(120))") + (url.isEmpty ? "" : " · URL \(url.clipped(160))")]
        if partial { lines.append("Partial view. Missing controls may still exist.") }
        var used = lines[0].count
        let web = nodes.contains { $0.page }
        for group in web ? [true, false] : [false] {
            if web { lines.append(group ? "PAGE" : "TOOLBAR") }
            for n in nodes where n.page == group {
                if !n.interactive && (!texts || n.label.isEmpty) { continue }
                let l = Self.line(n)
                if used + l.count > limit { lines.append("…"); return lines.joined(separator: "\n") }
                used += l.count + 1
                lines.append(l)
            }
        }
        return lines.joined(separator: "\n")
    }
    static func line(_ n: UINode) -> String {
        if !n.interactive { return "\"" + n.label.clipped(200) + "\"" }
        var s = "\(n.id) \(n.role) \"\(n.label.clipped(90))\""
        if n.secure { s += " [protected]" }
        else if !n.value.isEmpty, n.value != n.label { s += " = \"\(n.value.clipped(100))\"" }
        if n.focused { s += " focused" }
        if n.selected { s += " on" }
        if !n.enabled { s += " disabled" }
        return s
    }

    /// Finds the same control again in a fresh snapshot. Anything ambiguous is refused.
    func same(as old: UINode) -> UINode? {
        let hits = nodes.filter {
            $0.role == old.role && $0.label == old.label && $0.page == old.page &&
            $0.secure == old.secure && (old.identifier.isEmpty || $0.identifier == old.identifier)
        }
        // OCR labels and anonymous fields lack a stable identity.
        if hits.count == 1, old.role != "seen", !old.identifier.isEmpty || !old.label.isEmpty { return hits[0] }
        let near = hits.filter { abs($0.center.x - old.center.x) < 4 && abs($0.center.y - old.center.y) < 4 }
        return near.count == 1 ? near[0] : nil
    }
}

/// One command of the menu bar.
public struct MenuCommand: Sendable, Equatable {
    public var path: [String], enabled: Bool, checked: Bool
    public init(path: [String], enabled: Bool = true, checked: Bool = false) { self.path = path; self.enabled = enabled; self.checked = checked }
    public var title: String { path.last ?? "" }
    private static func plain(_ s: String) -> String { s.replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "").trimmingCharacters(in: .whitespaces).folded }

    /// "Ablage > Neues Fenster", or only the last part where that is unique.
    static func find(_ wanted: String, in all: [MenuCommand]) throws -> MenuCommand {
        let p = wanted.split(whereSeparator: { ">→▸".contains($0) }).map { plain(String($0)) }.filter { !$0.isEmpty }
        guard let last = p.last else { throw SkyError("menu needs a path such as File > New", .invalid) }
        let exact = all.filter { $0.path.map(plain) == p }
        if exact.count == 1 { return exact[0] }
        let named = all.filter { plain($0.title) == last && Array($0.path.map(plain).suffix(p.count)) == p }
        if named.count == 1 { return named[0] }
        let words = (wanted.split(whereSeparator: { ">→▸".contains($0) }).last.map(String.init) ?? "").words.map(\.folded).filter { $0.count > 3 }
        let near = named.isEmpty ? all.filter { c in words.contains { plain(c.path.joined(separator: " ")).contains($0) } } : named
        throw SkyError("No single menu command \"\(wanted)\"." + (near.isEmpty ? " Use action menus to list them." : " Similar: " + near.prefix(12).map { $0.path.joined(separator: " > ") }.joined(separator: "; ")), .invalid)
    }
    static func render(_ all: [MenuCommand], _ app: String, limit: Int = 7000) -> String {
        var out = "MENUS OF \(app)", used = out.count
        for (top, list) in Dictionary(grouping: all.enumerated(), by: { $0.element.path.first ?? "" }).sorted(by: { ($0.value.first?.offset ?? 0) < ($1.value.first?.offset ?? 0) }) {
            let l = "\n\(top): " + list.map { c in c.element.path.dropFirst().joined(separator: " > ").clipped(80) + (c.element.checked ? " ✓" : "") + (c.element.enabled ? "" : " (disabled)") }.joined(separator: " | ")
            if used + l.count > limit { out += l.prefix(max(0, limit - used)) + "…"; break }
            out += l; used += l.count
        }
        return out
    }
}

/// Local rules on the actual target. The planner cannot talk its way around them.
public enum Guard {
    static let danger = try! NSRegularExpression(pattern: #"lösch|loesch|entfern|papierkorb|vernicht|verwerf|ersetzen|überschreib|zurücksetz|entleer|formatier|kauf|bezahl|zahlung|kostenpflicht|bestell|buchen|buchung|überweis|abonn|veröffent|\bposten\b|teilen|freigeb|versend|senden|abschick|absend|hochlad|erlaub|zulassen|zugriff|bestätig|akzept|zustimm|install|ausführ|kündig|abmeld|delete|erase|destroy|remove|discard|trash|overwrite|reset|purchase|\bbuy\b|checkout|\bpay\b|place order|order now|subscribe|transfer|\bsend\b|submit|publish|share|upload|grant|allow|accept|agree|confirm|execute|sign out|log out|\bpost\b"#, options: [.caseInsensitive])
    static let sensitive = try! NSRegularExpression(pattern: #"terminal|iterm|konsole|skripteditor|script editor|passw|schlüsselbund|keychain|bitwarden|1password|console|warp|ghostty|alacritty|kitty|wezterm|\bbank"#, options: [.caseInsensitive])
    /// Pages of System Settings where a wrong click weakens this Mac or an account. All others may be used freely.
    static let guarded = try! NSRegularExpression(pattern: #"datenschutz|sicherheit|privacy|security|passw|touch id|face id|sperr|lock screen|benutz|users|gruppen|apple.?account|apple.?id|icloud|familie|family|freigabe|sharing|entwickler|developer|profil|geräteverwaltung|device management|übertragen|transfer|zurücksetzen|reset|startvolume|startup|wallet|internetaccount|internet account|anmelde|login|bildschirmzeit|screen time|vpn|filter|fernverwaltung|remote|netzwerk|network|time machine"#, options: [.caseInsensitive])
    static let settingsApps: Set<String> = ["systemeinstellungen", "system settings"]
    static func hit(_ r: NSRegularExpression, _ s: String) -> Bool { r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }

    public static func reason(app: String, window: String = "", targets: [UINode], keys: [String]) -> String? {
        if hit(sensitive, app) { return L("Geschützte App", "Protected app") }
        if settingsApps.contains(app.lowercased()) {
            // Walking through the pages changes nothing. The sidebar consists of rows.
            for n in targets where n.role != "row" && n.role != "search" && (window.isEmpty || hit(guarded, window) || hit(guarded, n.label)) { return L("Geschützte Einstellung", "Protected setting") + (window.isEmpty ? "" : " · " + window) }
            if targets.isEmpty, !keys.isEmpty, hit(guarded, window) { return L("Geschützte Einstellung", "Protected setting") + " · " + window }
        }
        for n in targets where !n.isField {
            if n.label.isEmpty { return L("Unbeschriftetes Ziel", "Unlabelled target") }
            if hit(danger, n.label) { return n.label.clipped(60) }
        }
        for k in keys where !safeKeys.contains(k) { return L("Tastenkürzel \(k)", "Shortcut \(k)") }
        return nil
    }
    /// Return and space press whatever has the focus. They only pass where the focus is known to be a text field.
    static func keyboard(_ steps: [ScreenTool.Step], in s: UISnapshot) -> String? {
        var focus = s.nodes.first { $0.focused }
        for step in steps {
            switch step {
            case .press(let i): focus = s.node(i).flatMap { $0.isField ? $0 : nil }
            case .write(let i, let text, let submit):
                focus = s.node(i)
                // A line break in a one-line field acts like Return.
                if text.contains(where: \.isNewline), focus?.role != "textarea" { return L("Eingabe abschicken", "Submit this input") }
                // Return in a search or address field only navigates. Elsewhere it may send something.
                if submit, focus?.role != "search" { return L("Eingabe abschicken", "Submit this input") }
            case .key("enter"): if focus?.role != "search" { return L("Eingabetaste", "Return key") }; focus = nil
            case .key("backspace"): if focus?.isField != true { return L("Löschtaste", "Delete key") }
            case .key("space"): if focus?.isField != true { return L("Leertaste", "Space bar") }
            case .key: focus = nil
            case .scroll, .wait: break
            case .double, .context, .menu: focus = nil
            }
        }
        return nil
    }
    static let safeKeys: Set<String> = ["tab", "escape", "up", "down", "left", "right", "space", "enter", "pageup", "pagedown", "home", "end", "cmd+f", "cmd+t", "cmd+n", "cmd+l", "cmd+r", "cmd+a", "cmd+c", "cmd+z", "cmd+shift+z", "cmd+x", "cmd+v", "cmd+s", "cmd+w", "cmd+o", "cmd+b", "cmd+i", "cmd+u", "cmd+g", "cmd+k", "cmd+m", "cmd+h",
        "cmd+1", "cmd+2", "cmd+3", "cmd+4", "cmd+5", "cmd+6", "cmd+7", "cmd+8", "cmd+9", "cmd+shift+n", "cmd+shift+t", "cmd+shift+f", "cmd+shift+g", "shift+left", "shift+right", "shift+up", "shift+down", "alt+left", "alt+right", "ctrl+shift+tab", "backspace", "cmd+left", "cmd+right", "cmd+up", "cmd+down", "shift+tab", "cmd+[", "cmd+]", "cmd+plus", "cmd+minus", "cmd+0", "cmd+,", "ctrl+tab"]
}
