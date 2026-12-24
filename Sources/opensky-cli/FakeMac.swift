// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import Foundation
import OpenSkyCore

/// A Mac that exists only in memory. The real planner and the real screen tool work on it, so long jobs can be scored
/// without moving anything on the actual screen.
actor FakeMac: Desktop, SystemSwitches {
    var front_ = "Finder", state: [String: String] = ["bluetooth": "off", "wifi": "on", "dark_mode": "off", "night_shift": "off"], bright = 60
    var page = "Allgemein", scrolled = false, sheet = "", query = ""
    var notes: [(String, String)] = [("Ideen", "Alte Notiz")], open = 0
    var mail = (1...12).map { "Angebot \($0) – Newsletter" }, chosen = -1, archived = 0
    var player = "menu", covered = 0, field = ["Vorname": "", "Nachname": "", "Ort": ""], step = 1
    private(set) var log: [String] = []

    nonisolated static let apps = ["Finder", "Systemeinstellungen", "Notizen", "Mail", "Sternenflug", "Formular"]
    func launch(_ n: String) -> Bool { guard let a = Self.apps.first(where: { $0.lowercased() == n.lowercased() || ($0 == "Systemeinstellungen" && n.lowercased().contains("settings")) }) else { return false }; front_ = a; log.append("open \(a)"); return true }

    // MARK: Desktop
    func front() -> FrontApp { FrontApp(name: front_, pid: Int32(Self.apps.firstIndex(of: front_)! + 10)) }
    func window(_ app: FrontApp) -> Int { (Int(app.pid) * 10) + (sheet.isEmpty ? 0 : 1) }
    func snapshot(_ app: FrontApp) -> UISnapshot {
        var n: [UINode] = [], y = 60.0
        func add(_ role: String, _ label: String, value: String = "", on: Bool = false, x: Double = 400, enabled: Bool = true) {
            let acts: Set<String> = ["text", "heading"].contains(role) ? [] : ["press"]
            n.append(UINode(id: n.count + 1, role: role, label: label, value: value, frame: CGRect(x: x, y: y, width: 160, height: 20), actions: acts, enabled: enabled, selected: on)); y += 24
        }
        var title = front_
        switch front_ {
        case "Systemeinstellungen":
            title = page
            add("search", "Suchen", value: query, x: 100)
            let pages = ["WLAN", "Bluetooth", "Netzwerk", "Batterie", "Allgemein", "Bedienungshilfen", "Erscheinungsbild", "Schreibtisch & Dock", "Displays", "Tastatur", "Maus", "Ton", "Mitteilungen", "Datenschutz & Sicherheit"]
            for p in pages where query.isEmpty || p.lowercased().contains(query.lowercased()) { add("row", p, on: p == page, x: 100) }
            y = 60; add("heading", page)
            switch page {
            case "Bluetooth": add("switch", "Bluetooth", on: state["bluetooth"] == "on")
            case "Schreibtisch & Dock":
                if !scrolled { add("slider", "Größe", value: "40 (0 to 100)"); add("menu", "Position auf dem Bildschirm", value: "Unten"); add("switch", "Im Dock-Symbol minimieren", on: false) }
                else { add("switch", "Dock automatisch ein- und ausblenden", on: state["dock"] == "on"); add("switch", "Geöffnete Apps mit Indikatoren versehen", on: true) }
            case "Maus": add("slider", "Zeigerbewegung", value: "\(state["mouse"] ?? "4") (0 to 10)"); add("switch", "Natürliches Scrollen", on: true)
            case "Ton": add("switch", "Startton abspielen", on: state["chime"] != "off"); add("switch", "Töne der Benutzeroberfläche abspielen", on: state["uisound"] != "off")
            default: add("text", "Keine Einstellungen in dieser Vorschau")
            }
        case "Notizen":
            add("search", "Suchen", x: 100)
            for (i, x) in notes.enumerated() { add("row", x.0, on: i == open, x: 100) }
            y = 60; if sheet == "pdf" { add("field", "Sichern unter", value: notes[open].0); add("button", "Abbrechen"); add("button", "Sichern") } else if notes.indices.contains(open) { add("textarea", "Notiz", value: notes[open].0 + (notes[open].1.isEmpty ? "" : "\n" + notes[open].1)) }
        case "Mail":
            for (i, m) in mail.enumerated() { add("row", m, on: i == chosen, x: 100) }
            y = 60; add("button", "Archivieren", enabled: chosen >= 0); add("button", "Antworten", enabled: chosen >= 0); add("text", chosen >= 0 && mail.indices.contains(chosen) ? "Betreff: " + mail[chosen] : "Keine E-Mail ausgewählt")
        case "Sternenflug": add("button", "Schließen", x: 10)
        case "Formular":
            add("heading", "Schritt \(step) von 3")
            if step == 1 { for k in ["Vorname", "Nachname"] { add("field", k, value: field[k]!) } } else if step == 2 { add("field", "Ort", value: field["Ort"]!) } else { add("text", "Vielen Dank, \(field["Vorname"]!) \(field["Nachname"]!) aus \(field["Ort"]!)") }
            if step < 3 { add("button", "Weiter") }
        default: add("row", "Dokumente"); add("row", "Downloads"); add("row", "Bilder"); add("button", "Zurück"); add("button", "Vor"); add("button", "Teilen"); add("search", "Suchen")
        }
        return UISnapshot(app: front_, window: title, nodes: n, place: window(app))
    }
    func sight(_ app: FrontApp) -> [UINode] {
        guard front_ == "Sternenflug" else { return [] }
        let words = player == "menu" ? ["Neues Spiel", "Optionen", "Beenden"] : player == "options" ? ["Musik: \(state["game"] == "off" ? "Aus" : "An")", "Zurück"] : ["Punkte 0"]
        return words.enumerated().map { i, w in UINode(id: 9000 + i, role: "seen", label: w, frame: CGRect(x: 300, y: 200 + i * 60, width: 200, height: 30), actions: ["click"]) }
    }
    func menus(_ app: FrontApp) -> [MenuCommand] {
        switch front_ {
        case "Notizen": [["Ablage", "Neue Notiz"], ["Ablage", "Neuer Ordner"], ["Ablage", "Exportieren als", "PDF …"], ["Bearbeiten", "Kopieren"], ["Fenster", "Im Dock ablegen"]].map { MenuCommand(path: $0) }
        case "Mail": [["Ablage", "Neue E-Mail"], ["E-Mail", "Archivieren"], ["E-Mail", "Als gelesen markieren"]].map { MenuCommand(path: $0) }
        default: [MenuCommand(path: ["Ablage", "Fenster schließen"])]
        }
    }
    func perform(_ s: ScreenTool.Step, on node: UINode?) -> Bool {
        let l = node?.label ?? ""
        log.append("\(s) \(l)")
        switch (front_, s) {
        case ("Systemeinstellungen", .press):
            if node?.role == "row" { page = l; scrolled = false }
            else if l == "Bluetooth" { flip("bluetooth", "off") } else if l.hasPrefix("Dock auto") { flip("dock", "off") } else if l == "Startton abspielen" { flip("chime", "on") } else if l.hasPrefix("Töne der") { flip("uisound", "on") }
        case ("Systemeinstellungen", .scroll(_, let n)): if n < 0 { scrolled = true } else { scrolled = false }
        case ("Systemeinstellungen", .write(_, let t, _)): if node?.role == "search" { query = t } else if l == "Zeigerbewegung" { state["mouse"] = t }
        case ("Notizen", .menu(let p)): if p.last == "Neue Notiz" { notes.insert(("Neue Notiz", ""), at: 0); open = 0 } else if p.last == "PDF …" { sheet = "pdf" }
        case ("Notizen", .key("cmd+n")): notes.insert(("Neue Notiz", ""), at: 0); open = 0
        case ("Notizen", .write(_, let t, _)): if sheet.isEmpty { let p = t.split(separator: "\n", maxSplits: 1).map(String.init); notes[open] = (p.first ?? "", p.count > 1 ? p[1] : "") }
        case ("Notizen", .press): if node?.role == "row" { open = notes.firstIndex { $0.0 == l } ?? open } else if l == "Sichern" { state["pdf"] = notes[open].0 + "|" + notes[open].1; sheet = "" } else if l == "Abbrechen" { sheet = "" }
        case ("Mail", .press):
            if node?.role == "row" { chosen = mail.firstIndex(of: l) ?? -1 }
            // The button does nothing for the first two tries, as a covered control would.
            else if l == "Archivieren" { covered += 1; if covered <= 2 { return false }; archive() }
        case ("Mail", .menu(let p)): if p.last == "Archivieren" { archive() }
        case ("Sternenflug", .press): if l == "Optionen" { player = "options" } else if l.hasPrefix("Musik") { flip("game", "on") } else if l == "Zurück" { player = "menu" } else if l == "Neues Spiel" { player = "game" }
        case ("Formular", .write(_, let t, _)): field[l] = t
        case ("Formular", .press): if l == "Weiter" { step += 1 }
        default: break
        }
        return true
    }
    private func archive() { if mail.indices.contains(chosen) { mail.remove(at: chosen); archived += 1; chosen = -1 } }
    private func flip(_ k: String, _ start: String) { state[k] = (state[k] ?? start) == "on" ? "off" : "on" }

    // MARK: Switches
    func isOn(_ i: SystemTool.Item) -> Bool? { state[i.rawValue] == "on" }
    func turn(_ i: SystemTool.Item, _ on: Bool) -> Bool { state[i.rawValue] = on ? "on" : "off"; log.append("switch \(i.rawValue) \(on)"); return true }
    func brightness() -> Int? { bright }
    func setBrightness(_ p: Int) -> Bool { bright = p; return true }
    func devices() -> [SystemTool.Device] { [.init(name: "AirPods Pro", address: "1", connected: state["pods"] == "on"), .init(name: "Magic Mouse", address: "2", connected: false, input: true)] }
    func connect(_ d: SystemTool.Device, _ on: Bool) -> Bool { state["pods"] = on ? "on" : "off"; return true }
    func open(_ id: String) -> Bool { front_ = "Systemeinstellungen"; page = ["com.apple.BluetoothSettings": "Bluetooth", "com.apple.Desktop-Settings.extension": "Schreibtisch & Dock", "com.apple.Mouse-Settings.extension": "Maus", "com.apple.Sound-Settings.extension": "Ton"][id] ?? "Allgemein"; scrolled = false; log.append("page \(page)"); return true }
}

/// Opens apps on the pretended Mac. Everything else about the tool is real.
struct FakeOpen: Tool {
    let real = MacTool(AppIndex())
    let mac: FakeMac
    init(mac: FakeMac) { self.mac = mac }
    var name: String { real.name }; var summary: String { real.summary }; var parameters: JSON { real.parameters }
    func run(_ a: JSON, _ x: ToolContext) async throws -> ToolOutput {
        guard a["action"].string == "open_app" else { return .done("Mac " + (a["action"].string ?? "")) }
        guard await mac.launch(a["app"].string ?? "") else { throw SkyError("“\(a["app"].string ?? "")” is not installed.") }
        return .done(a["app"].string ?? "")
    }
}

struct Job: Sendable { var say: String, app = "Finder", done: @Sendable (FakeMac, Reply) async -> Bool }
let jobs: [Job] = [
    Job(say: "Mach mein Bluetooth an") { m, _ in await m.state["bluetooth"] == "on" },
    Job(say: "Mach den Dunkelmodus an und den Bildschirm auf 30 Prozent") { m, _ in let b = await m.bright; return await m.state["dark_mode"] == "on" && b == 30 },
    Job(say: "Verbinde meine AirPods") { m, _ in await m.state["pods"] == "on" },
    Job(say: "Mach dass das Dock sich automatisch ausblendet") { m, _ in await m.state["dock"] == "on" },
    Job(say: "Schalte den Startton vom Mac aus") { m, _ in await m.state["chime"] == "off" },
    Job(say: "Stell die Mausgeschwindigkeit auf 8") { m, _ in await m.state["mouse"] == "8" },
    Job(say: "Leg in Notizen eine neue Notiz Einkauf an mit Milch, Eier und Brot und exportier sie als PDF") { m, _ in let p = await m.state["pdf"] ?? ""; return p.contains("Einkauf") && p.contains("Milch") && p.contains("Brot") },
    Job(say: "Archiviere alle Newsletter in Mail, eine nach der anderen") { m, _ in await m.archived == 12 },
    Job(say: "Mach im Spiel Sternenflug die Musik aus") { m, _ in await m.state["game"] == "off" },
    Job(say: "Füll das Formular aus: Max Muster aus Bremen, und geh bis zum Ende durch", app: "Formular") { m, _ in let f = await m.field; let s = await m.step; return s == 3 && f["Vorname"] == "Max" && f["Nachname"] == "Muster" && f["Ort"] == "Bremen" },
    Job(say: "Öffne die Systemeinstellungen") { m, r in let f = await m.front_; return f == "Systemeinstellungen" && r.modelCalls == 1 },
]

/// Scores whole jobs on the pretended Mac.
func evaluateJobs(_ filter: String?, model name: String?) async {
    let model = ChatClient(key: { cliKey })
    await model.warm()
    await withTaskGroup(of: (Int, String, Bool).self) { g in
        for (i, j) in jobs.enumerated() where filter == nil || j.say.folded.contains(filter!.folded) {
            g.addTask {
                let mac = FakeMac(), c = Connections(cache: nil), calls = CallLog(); _ = await mac.launch(j.app)
                let others = Sim.tools(calls).filter { !["mac", "screen", "settings"].contains($0.name) }
                let a = Assistant(model: model, tools: others + [FakeOpen(mac: mac), SystemTool(mac), ScreenTool(mac)]) { .init(stable: Sim.stable, live: Sim.live) }
                _ = c
                let asked = Questions(); var h = Hooks()
                h.confirm = { q in await asked.add(q); return true }
                let r = await a.run(j.say, app: mac.front(), hooks: h), ok = await j.done(mac, r)
                var s = "\(ok ? "✓" : "✗") \(j.say)\n    \(r.kind) \(r.ms) ms, \(r.modelCalls) Aufrufe, $\(String(format: "%.5f", r.usage.cost)), Rückfragen \(await asked.list.count): \(r.text)"
                if !ok || filter != nil { for m in await a.transcript() where m.role != .user { s += "\n      [\(m.role)] \(m.text.replacingOccurrences(of: "\n", with: " / ").prefix(260))" + m.calls.map { " → \($0.name) \($0.args.text.prefix(300))" }.joined() }; s += "\n      ASKED \(await asked.list)" }
                return (i, s, ok)
            }
        }
        var out: [(Int, String, Bool)] = []
        for await r in g { out.append(r) }
        for r in out.sorted(by: { $0.0 < $1.0 }) { print(r.1) }
        print("\nerledigt \(out.count(where: \.2))/\(out.count)")
    }
}
actor Questions { var list: [String] = []; func add(_ q: String) { list.append(q) } }
