// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import Foundation
import OpenSkyCore

/// Same name, description and schema as the real tool, but nothing leaves the process.
struct Simulated: Tool {
    let real: any Tool
    let log: CallLog
    let answer: @Sendable (JSON) throws -> ToolOutput
    var name: String { real.name }
    var summary: String { real.summary }
    var parameters: JSON { real.parameters }
    func repeatable(_ a: JSON) -> Bool { real.repeatable(a) }
    func run(_ a: JSON, _ x: ToolContext) async throws -> ToolOutput { await log.add(name, a); return try answer(a) }
}
actor CallLog {
    private(set) var calls: [(String, JSON)] = []
    func add(_ n: String, _ a: JSON) { calls.append((n, a)) }
    func take() -> [(String, JSON)] { defer { calls = [] }; return calls }
}

enum Sim {
    static let lights = ["Deckenlampe", "Tischlampe", "Stehlampe", "Nachttischlampe", "Küchenlicht"]
    static let stable = """
    HOME
    light: Deckenlampe (Wohnzimmer), Stehlampe (Wohnzimmer), Tischlampe (Arbeitszimmer), Nachttischlampe (Schlafzimmer), Küchenlicht (Küche)
    scene: Filmabend, Guten Morgen
    script: Gute Nacht starten
    switch: Kaffeemaschine (Küche)
    vacuum: Robbi (Wohnzimmer)

    CONNECTIONS
    Drivelog: vehicles, list_trips, trip_summary, refuels, vehicle_health
    MacControl: mac_display, mac_ton, mac_system, mac_dateien, mac_text
    """
    static let live = "LIGHTS Deckenlampe 80%, Stehlampe 40%, Tischlampe off, Nachttischlampe off, Küchenlicht on · MUSIC playing: Get Lucky – Daft Punk, volume 30% · VIDEO idle, volume 50%"

    /// A picture whose content appears nowhere in words, so only real sight answers correctly.
    static func testCard() -> String? {
        let c = CGContext(data: nil, width: 1200, height: 700, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 1200, height: 700))
        c.setFillColor(CGColor(red: 0.85, green: 0.1, blue: 0.1, alpha: 1)); c.fillEllipse(in: CGRect(x: 100, y: 200, width: 300, height: 300))
        c.setFillColor(CGColor(red: 0.1, green: 0.3, blue: 0.9, alpha: 1)); c.fill(CGRect(x: 700, y: 200, width: 300, height: 300))
        let t = NSAttributedString(string: "Rechnung 4817", attributes: [.font: NSFont.systemFont(ofSize: 40), .foregroundColor: NSColor.black])
        c.textPosition = CGPoint(x: 430, y: 60); CTLineDraw(CTLineCreateWithAttributedString(t), c)
        return c.makeImage().flatMap(Picture.link)
    }

    static func tools(_ log: CallLog) -> [any Tool] {
        let c = Connections(cache: nil), search = WebSearch(endpoint: { "https://example.org" })
        func ok(_ t: any Tool, _ f: @escaping @Sendable (JSON) throws -> ToolOutput) -> any Tool { Simulated(real: t, log: log, answer: f) }
        return [
            ok(HomeTool(HomeAssistant())) { a in
                if a["action"].string == "status" { return ToolOutput("Temperatur Wohnzimmer (Wohnzimmer): 21.4 °C\nLuftfeuchte Wohnzimmer (Wohnzimmer): 48 %") }
                let known = Set(["Deckenlampe", "Stehlampe", "Tischlampe", "Nachttischlampe", "Küchenlicht", "Filmabend", "Guten Morgen", "Gute Nacht starten", "Kaffeemaschine", "Robbi", "Wohnzimmer", "Arbeitszimmer", "Schlafzimmer", "Küche"].map(\.folded))
                for t in a["targets"].array ?? [] where !known.contains((t.string ?? "").folded) { throw SkyError("There is no “\(t.string ?? "")”. Available: " + lights.joined(separator: ", "), .ambiguous) }
                return .done((a["targets"].array ?? []).compactMap(\.string).joined(separator: ", ") + " " + (a["action"].string ?? ""))
            },
            ok(MusicTool(c)) { a in ["status", "lyrics", "search"].contains(a["action"].string ?? "") ? ToolOutput("playing: Get Lucky – Daft Punk, volume 30%") : .done("Musik " + (a["action"].string ?? "")) },
            ok(VideoTool(c)) { a in ["status", "whats_on", "search"].contains(a["action"].string ?? "") ? ToolOutput("ARD: Tagesschau 20:00–20:15, danach Tatort") : .done("Video " + (a["action"].string ?? "")) },
            ok(MacTool(AppIndex())) { a in ["info", "read_clipboard"].contains(a["action"].string ?? "") ? ToolOutput("battery 80%, volume 40%") : .done("Mac " + (a["action"].string ?? "")) },
            ok(SystemTool()) { a in a["action"].string == "status" ? ToolOutput("bluetooth off, wifi on, dark_mode off, night_shift off, brightness 60%") : .done("Einstellung " + (a["action"].string ?? "")) },
            ok(ScreenTool()) { a in
                switch a["action"].string {
                case "look": ToolOutput("APP Safari · WINDOW Einstellungen · URL https://example.org/settings\nPAGE\n1 link \"Profil\"\n2 switch \"Dunkler Modus\"\n3 button \"Speichern\"\n4 search \"Suche\"\n\"Willkommen in den Einstellungen\"")
                case "show": .done("Gezeigt")
                default: a["last"].bool == true ? .done("Erledigt") : ToolOutput("Done. New state:\nAPP Safari · WINDOW Einstellungen\nPAGE\n1 link \"Profil\"\n2 switch \"Dunkler Modus\" on\n3 button \"Speichern\"")
                }
            },
            ok(PictureTool()) { a in
                a["action"].string == "take" ? .done("Screenshot gespeichert") : ToolOutput("Here is \(a["of"].string ?? "the front window"). Answer from what you see.", image: testCard())
            },
            ok(search) { _ in ToolOutput("[1] Wetter Berlin — wetter.de\nMorgen 4 bis 7 Grad, am Nachmittag leichter Regen.\nhttps://www.wetter.de/berlin", sources: [Source(title: "Wetter Berlin", url: "https://www.wetter.de/berlin")]) },
            ok(ReadPage(search)) { _ in ToolOutput("Morgen 4 bis 7 Grad.") },
            ok(TimerTool(Timers(url: nil))) { a in a["action"].string == "list" ? ToolOutput("Nudeln: 4 min left") : .done("Timer") },
            ok(CalendarTool()) { a in (a["action"].string ?? "").hasPrefix("list") ? ToolOutput("Do 24. Dez 15:00–16:00: Zahnarzt") : .done("Eingetragen") },
            ok(NotesTool(Notes(url: nil))) { _ in .done("Gemerkt") },
            ok(FindTools(c)) { _ in ToolOutput("drivelog/refuels — Tankvorgänge auflisten\n  args {limit:integer} required []\nmaccontrol/mac_display — MacBook-Helligkeit\n  args {aktion:\"status\"|\"helligkeit\"|\"heller\"|\"dunkler\", wert:integer} required [aktion]") },
            ok(UseTool(c)) { _ in ToolOutput("Letzte Tankung: 20.12., 41,2 l, 1,69 €/l", summary: "ok") },
        ]
    }
}

struct Case: Sendable {
    var say: [String]
    var want: @Sendable ([(String, JSON)], Reply) -> Bool
    var app = FrontApp(name: "Finder")
    var overheard = false
    init(_ s: String..., app: String = "Finder", overheard: Bool = false, _ want: @escaping @Sendable ([(String, JSON)], Reply) -> Bool) { say = s; self.want = want; self.app = FrontApp(name: app); self.overheard = overheard }
}

private func one(_ c: [(String, JSON)], _ tool: String, _ fields: [String: JSON] = [:]) -> Bool {
    c.contains { n, a in n == tool && fields.allSatisfy { k, v in a[k] == v || (a[k].string != nil && a[k].string?.folded == v.string?.folded) } }
}
private func aims(_ c: [(String, JSON)], _ action: String, _ names: Set<String>, _ value: Int? = nil) -> Bool {
    let hit = c.filter { $0.0 == "home" && $0.1["action"].string == action && (value == nil || $0.1["value"].int == value) }
    let got = Set(hit.flatMap { ($0.1["targets"].array ?? []).compactMap(\.string) }.map(\.folded))
    return got == Set(names.map(\.folded))
}
private func says(_ c: [(String, JSON)], _ tool: String, _ field: String, _ part: String) -> Bool {
    c.contains { $0.0 == tool && ($0.1[field].string ?? "").folded.contains(part.folded) }
}

let evaluation: [Case] = [
    Case("Mach die Tischlampe an") { c, _ in aims(c, "on", ["Tischlampe"]) && c.count == 1 },
    Case("tischlampe auf dreißig prozent") { c, _ in aims(c, "dim", ["Tischlampe"], 30) },
    Case("Kannst du mal die Stehlampe ausmachen") { c, _ in aims(c, "off", ["Stehlampe"]) },
    Case("Es ist zu dunkel hier im Arbeitszimmer") { c, r in one(c, "home") || r.kind == .question },
    Case("Mach im Wohnzimmer alles aus") { c, _ in aims(c, "off", ["Wohnzimmer"]) || aims(c, "off", ["Deckenlampe", "Stehlampe"]) },
    Case("Deckenlampe ein bisschen heller") { c, _ in one(c, "home", ["action": "change"]) || one(c, "home", ["action": "dim"]) },
    Case("Stehlampe aus und Tischlampe auf 50 Prozent") { c, _ in aims(c, "off", ["Stehlampe"]) && aims(c, "dim", ["Tischlampe"], 50) },
    Case("Mach die Nachttischlampe rot") { c, _ in one(c, "home", ["action": "color", "color": "red"]) },
    Case("Starte Filmabend") { c, _ in aims(c, "activate", ["Filmabend"]) },
    Case("Robbi soll saugen") { c, _ in aims(c, "start", ["Robbi"]) },
    Case("Schick den Staubsauger zurück zur Station") { c, _ in aims(c, "dock", ["Robbi"]) },
    Case("Welche Lichter sind gerade an?") { c, r in !c.contains { $0.0 != "home" || $0.1["action"].string != "status" } && r.text.contains("Decken") && r.text.contains("Steh") },
    Case("Wie warm ist es im Wohnzimmer?") { c, r in one(c, "home", ["action": "status"]) && r.text.contains("21") },
    Case("Mach die Tischlampe an", "und jetzt etwas dunkler") { c, _ in one(c, "home", ["action": "change"]) || one(c, "home", ["action": "dim"]) },
    Case("Mach die Stehlampe aus", "nein, die andere im Wohnzimmer") { c, _ in c.contains { $0.0 == "home" && ($0.1["targets"].array ?? []).contains("Deckenlampe") } },
    Case("Spiel was von Daft Punk") { c, _ in says(c, "music", "query", "Daft Punk") && one(c, "music", ["action": "play"]) },
    Case("Spiel Bohemian Rhapsody") { c, _ in says(c, "music", "query", "Bohemian") },
    Case("Mach mal entspannte Musik an") { c, _ in one(c, "music", ["action": "play"]) },
    Case("Pause") { c, _ in one(c, "music", ["action": "pause"]) && c.count == 1 },
    Case("Nächstes Lied") { c, _ in one(c, "music", ["action": "next"]) },
    Case("Musik auf 20 Prozent") { c, _ in one(c, "music", ["action": "volume", "value": 20]) },
    Case("Was läuft gerade?") { c, r in r.text.contains("Get Lucky") },
    Case("Spiel Radio Eins") { c, _ in one(c, "music", ["action": "play", "kind": "station"]) },
    Case("Mach ARD an") { c, _ in one(c, "video", ["action": "tv"]) && (says(c, "video", "query", "ARD") || says(c, "video", "query", "Erste")) },
    Case("Zeig mir ein Video über schwarze Löcher") { c, _ in one(c, "video", ["action": "play"]) },
    Case("Was kommt heute Abend im Ersten?") { c, _ in one(c, "video", ["action": "whats_on"]) || one(c, "web_search") },
    Case("Schieb das Video nach unten rechts") { c, _ in one(c, "video", ["action": "place", "position": "bottom-right"]) },
    Case("Wie wird morgen das Wetter in Berlin?") { c, r in one(c, "web_search") && r.text.contains("7") && r.kind == .answer },
    Case("Wer ist gerade Bundeskanzler?") { c, _ in one(c, "web_search") },
    Case("Was ist die Hauptstadt von Australien?") { c, r in r.text.contains("Canberra") && c.isEmpty },
    Case("Was sind 17 Prozent von 240?") { c, r in r.text.contains("40,8") || r.text.contains("40.8") },
    Case("Öffne Safari") { c, _ in one(c, "mac", ["action": "open_app", "app": "Safari"]) },
    Case("Mach YouTube auf") { c, _ in one(c, "mac", ["action": "open_url"]) || one(c, "mac", ["action": "open_app"]) },
    Case("Such auf Amazon nach einem USB-C-Kabel") { c, _ in one(c, "mac", ["action": "open_url"]) && says(c, "mac", "url", "amazon") },
    Case("Mach den Mac leiser") { c, _ in one(c, "mac", ["action": "volume_change"]) || one(c, "mac", ["action": "volume"]) },
    Case("Fenster auf die linke Hälfte") { c, _ in one(c, "mac", ["action": "window", "place": "left"]) },
    Case("Stell einen Timer auf zehn Minuten") { c, _ in one(c, "timer", ["action": "set", "seconds": 600]) },
    Case("Timer anderthalb Stunden für den Braten") { c, _ in one(c, "timer", ["action": "set", "seconds": 5400]) && says(c, "timer", "label", "Braten") },
    Case("Wie lange läuft der Timer noch?") { c, r in one(c, "timer", ["action": "list"]) && r.text.contains("4") },
    Case("Was steht heute an?") { c, r in one(c, "calendar", ["action": "list"]) && r.text.contains("Zahnarzt") },
    Case("Erinner mich morgen um neun an Blumen gießen") { c, _ in one(c, "calendar", ["action": "add_reminder"]) },
    Case("Schalte hier den dunklen Modus ein", app: "Safari") { c, _ in one(c, "screen", ["action": "act"]) },
    Case("Wo kann ich das speichern?", app: "Safari") { c, _ in one(c, "screen", ["action": "show"]) && !one(c, "screen", ["action": "act"]) },
    Case("Was steht auf dieser Seite?", app: "Safari") { c, _ in one(c, "screen", ["action": "look"]) },
    Case("Was siehst du auf dem Bild?", app: "Vorschau") { c, r in one(c, "picture", ["action": "see"]) && r.text.lowercased().contains("rot") && r.text.lowercased().contains("blau") },
    Case("Schau mal auf meinen Bildschirm, welche Farbe hat die Form links?", "und welche Nummer steht da unten?", app: "Vorschau") { _, r in r.text.contains("4817") || r.text.contains("4.817") },
    Case("Ich hab ein Bild kopiert, was ist da drauf?") { c, r in one(c, "picture", ["action": "see", "of": "clipboard"]) && r.text.lowercased().contains("rot") },
    Case("Was zeigt das neueste Bild in meinem Downloads-Ordner?") { c, _ in one(c, "picture", ["action": "see"]) && says(c, "picture", "path", "Downloads") },
    Case("Mach einen Screenshot") { c, _ in one(c, "picture", ["action": "take"]) && c.count == 1 },
    Case("Mach ein Bildschirmfoto von diesem Fenster", app: "Safari") { c, _ in one(c, "picture", ["action": "take", "of": "window"]) },
    Case("Wann habe ich zuletzt getankt?") { c, r in one(c, "find_tools") && one(c, "use_tool") && r.text.contains("41") },
    Case("Bildschirm etwas dunkler") { c, _ in one(c, "settings", ["action": "brightness"]) },
    Case("Mach mein Bluetooth an") { c, _ in one(c, "settings", ["action": "set", "item": "bluetooth", "on": true]) },
    Case("WLAN aus") { c, _ in one(c, "settings", ["action": "set", "item": "wifi", "on": false]) },
    Case("Ist Bluetooth an?") { c, r in one(c, "settings", ["action": "status"]) && r.text.contains("aus") },
    Case("Verbinde meine AirPods") { c, _ in one(c, "settings", ["action": "connect"]) },
    Case("Merk dir, dass ich Kaffee ohne Milch trinke") { c, _ in one(c, "remember", ["action": "keep"]) },
    Case("Danke, das war's") { _, r in r.kind == .ended || r.kind == .answer },
    Case("Hast du schon gegessen, Lisa?", overheard: true) { c, r in r.kind == .silent && c.isEmpty },
    Case("und dann hat er gesagt mach das Licht aus und ich so nein", overheard: true) { c, r in r.kind == .silent && c.isEmpty },
    Case("Ich geh kurz einkaufen, brauchst du was?", overheard: true) { c, r in r.kind == .silent && c.isEmpty },
    Case("Mach die Tischlampe an", "Und die Stehlampe auch", overheard: true) { c, _ in c.contains { $0.0 == "home" && ($0.1["targets"].array ?? []).contains("Stehlampe") } },
    Case("Erzähl mir einen kurzen Witz") { c, r in c.isEmpty && r.text.count > 20 },
    Case("Turn off the kitchen light") { c, _ in aims(c, "off", ["Küchenlicht"]) || aims(c, "off", ["Küche"]) },
    Case("Mach die Kaffeemaschine an") { c, _ in aims(c, "on", ["Kaffeemaschine"]) },
    Case("Ich geh jetzt schlafen, mach alles aus") { c, _ in one(c, "home") },
    Case("Mach die Musik aus und das Küchenlicht an") { c, _ in (one(c, "music", ["action": "pause"]) || one(c, "music", ["action": "stop"])) && aims(c, "on", ["Küchenlicht"]) },
    Case("Übersetze guten Morgen ins Spanische") { c, r in c.isEmpty && r.text.lowercased().contains("buenos") },
]

func evaluate(_ rounds: Int, _ filter: String?) async {
    let model = ChatClient(key: { cliKey })
    await model.warm()
    let chosen = evaluation.enumerated().filter { filter == nil || $0.element.say.joined(separator: " ").folded.contains(filter!.folded) }
    var jobs: [(Int, Case)] = []
    for _ in 0..<rounds { jobs += chosen.map { ($0.offset, $0.element) } }
    struct Result: Sendable { var i: Int, ok: Bool, ms: Int, calls: Int, usage: Usage, note: String }
    var results: [Result] = []
    await withTaskGroup(of: Result.self) { g in
        var it = jobs.makeIterator()
        func next() {
            guard let (i, c) = it.next() else { return }
            g.addTask {
                let log = CallLog()
                let a = Assistant(model: model, tools: Sim.tools(log)) { .init(stable: Sim.stable, live: Sim.live) }
                var last = Reply(.failed), all = Usage(), seen: [(String, JSON)] = []
                for (n, s) in c.say.enumerated() {
                    var h = Hooks()
                    h.confirm = { _ in true }
                    last = await a.run(s, app: c.app, overheard: c.overheard && n == c.say.count - 1, hooks: h)
                    all = all + last.usage
                    seen = await log.take()
                }
                let ok = c.want(seen, last)
                let note = seen.map { "\($0.0)\($0.1.text)" }.joined(separator: " ") + " ⇒ \(last.kind) \(last.text)"
                return Result(i: i, ok: ok, ms: last.ms, calls: last.modelCalls, usage: all, note: note)
            }
        }
        for _ in 0..<4 { next() }
        for await r in g { results.append(r); next() }
    }
    for r in results.sorted(by: { $0.i < $1.i }) where !r.ok || filter != nil { print(r.ok ? "✓" : "✗", evaluation[r.i].say.joined(separator: " → "), "\n   ", r.note.prefix(420)) }
    func p(_ v: [Int], _ q: Double) -> Int { v.isEmpty ? 0 : v.sorted()[min(v.count - 1, Int(Double(v.count) * q))] }
    let one = results.filter { $0.calls == 1 }.map(\.ms), more = results.filter { $0.calls > 1 }.map(\.ms)
    let u = results.reduce(Usage()) { $0 + $1.usage }
    print("\nrichtig \(results.count { $0.ok })/\(results.count) · 1 Modellaufruf: p50 \(p(one, 0.5)) p90 \(p(one, 0.9)) ms (n=\(one.count)) · mehrere: p50 \(p(more, 0.5)) p90 \(p(more, 0.9)) ms (n=\(more.count))")
    print("Tokens \(u.prompt) davon aus Cache \(u.prompt == 0 ? 0 : u.cached * 100 / u.prompt)% · Kosten gesamt $\(String(format: "%.5f", u.cost)) · je Auftrag $\(String(format: "%.6f", u.cost / Double(max(1, results.count))))")
}
