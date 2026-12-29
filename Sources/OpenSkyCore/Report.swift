// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Sums up the logs, so nobody has to read thousands of lines.
public enum Report {
    public static func make(hours: Double, now: Date = Date()) -> String {
        func read(_ f: String) -> [JSON] {
            [f + ".1.jsonl", f + ".jsonl"].flatMap { n in ((try? String(contentsOf: Paths.logs.appendingPathComponent(n), encoding: .utf8)) ?? "").split(separator: "\n").compactMap { try? JSON.parse(String($0)) } }
        }
        let from = now.addingTimeInterval(-hours * 3600).ISO8601Format(.iso8601(timeZone: .current, includingFractionalSeconds: true))
        func recent(_ l: [JSON]) -> [JSON] { l.filter { ($0["time"].string ?? "") >= from } }
        return text(events: recent(read("events")), dialog: recent(read("dialog")))
    }
    static func middle(_ v: [Int]) -> String {
        guard !v.isEmpty else { return "–" }
        let s = v.sorted()
        return "p50 \(s[s.count / 2]) · p90 \(s[min(s.count - 1, s.count * 9 / 10)]) · max \(s.last!) (n=\(s.count))"
    }
    static func count(_ v: [String]) -> String { Dictionary(grouping: v) { $0 }.map { ($0.key, $0.value.count) }.sorted { ($1.1, $0.0) < ($0.1, $1.0) }.map { "\($0.0) \($0.1)" }.joined(separator: ", ") }
    private static let parser: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS"; return f }()
    static func seconds(_ e: JSON) -> Double { parser.date(from: String((e["time"].string ?? "").prefix(23)))?.timeIntervalSince1970 ?? 0 }

    static func text(events: [JSON], dialog: [JSON]) -> String {
        func all(_ n: String) -> [JSON] { events.filter { $0["event"].string == n } }
        func numbers(_ l: [JSON], _ k: String) -> [Int] { l.compactMap { $0[k].int }.filter { $0 < 3_600_000 } }
        func clock(_ e: JSON) -> String { String((e["time"].string ?? "").dropFirst(5).prefix(14)).replacingOccurrences(of: "T", with: " ") }
        var o: [String] = []
        func title(_ s: String) { o.append("\n" + s) }
        guard !events.isEmpty else { return "Keine Einträge in diesem Zeitraum." }
        o.append("Zeitraum \(clock(events.first!)) bis \(clock(events.last!)) · \(events.count) Einträge")

        let turns = all("turn")
        title("AUFTRÄGE  \(turns.count): " + count(turns.map { $0["kind"].string ?? "?" }))
        o.append("  Ende der Sprache bis fertig, ms:  " + middle(numbers(turns, "since_speech_ms")))
        o.append("  bis zum ersten Wort, ms:          " + middle(numbers(turns, "first_text_ms")))
        let models = all("model")
        if !models.isEmpty { o.append("  Modellaufruf, ms:                 " + middle(numbers(models, "ms")) + " · Cache \(numbers(models, "cached").reduce(0, +) * 100 / max(1, numbers(models, "prompt").reduce(0, +))) %") }
        for t in turns.filter({ (4000..<3_600_000).contains($0["since_speech_ms"].int ?? 0) }).sorted(by: { $0["since_speech_ms"].int! > $1["since_speech_ms"].int! }).prefix(6) {
            let mine = events.filter { t["run"].int != nil && $0["run"] == t["run"] && $0["event"].string == "tool" && abs(seconds($0) - seconds(t)) < 900 }
            o.append("  langsam: \(clock(t))  \(t["since_speech_ms"].int!) ms, \(t["calls"].int ?? 0) Modellaufrufe  " + mine.map { "\($0["tool"].string ?? "") \($0["id"].string ?? $0["action"].string ?? "") \($0["ms"].int ?? 0)" }.joined(separator: " → ").clipped(240))
        }

        title("WERKZEUGE")
        for (n, l) in Dictionary(grouping: all("tool"), by: { ($0["tool"].string ?? "?") + " " + ($0["id"].string ?? $0["action"].string ?? "") }).sorted(by: { ($1.value.count, $0.key) < ($0.value.count, $1.key) }).prefix(25) {
            let bad = l.filter { $0["ok"].bool == false }
            o.append("  \(n): " + middle(numbers(l, "ms")) + (bad.isEmpty ? "" : " · FEHLER \(bad.count) (" + count(bad.map { $0["kind"].string ?? "?" }) + ")"))
        }

        let yes = all("voice").filter { $0["named"].bool == false }, no = all("other_voice")
        title("STIMME  mit Namen \(all("voice").count { $0["named"].bool == true }), Nachfragen angenommen \(yes.count), als fremd verworfen \(no.count)")
        for (n, l) in [("angenommen", yes), ("verworfen", no)] where !l.isEmpty {
            o.append("  \(n): leiser um dB " + middle(numbers(l, "quieter_db")) + " | Halbtöne " + middle(numbers(l, "semitones")))
        }
        let rooms = numbers(all("voice") + no, "room_db")
        if !rooms.isEmpty { o.append("  Raumgeräusch dB: " + middle(rooms)) }
        let foreign = all("attention").count { $0["mine"].bool == false }
        o.append("  Prüfung „für mich gemeint?“: ja \(all("attention").count - foreign), nein \(max(foreign, all("not_addressed").count)) · Rufname vermutlich überhört \(all("name_missed").count)")

        title("ABLAUF")
        for (n, l) in [("abgebrochen", all("cancelled").map { $0["phase"].string ?? "?" }), ("Rückfragen", all("confirm").map { $0["yes"].bool == true ? "ja" : "nein" }), ("Schritte am Bildschirm", all("screen").map { $0["effect"].string ?? "?" }),
                       ("Mikrofon", all("microphone").map { $0["state"].string ?? "?" })] where !l.isEmpty { o.append("  \(n): " + count(l)) }
        let special = events.compactMap { $0["event"].string }.filter { ["circling", "took_over", "listener_failed", "microphone_changed", "music_account", "dismissed", "steered", "hotkey_taken"].contains($0) }
        if !special.isEmpty { o.append("  Besonderes: " + count(special)) }
        if !all("picture").isEmpty { o.append("  Bilder: \(all("picture").count), ms " + middle(numbers(all("picture"), "ms")) + ", KB " + middle(numbers(all("picture"), "kb"))) }
        let songs = all("music_start")
        if !songs.isEmpty { o.append("  Musikstart: Dienst ms " + middle(numbers(songs, "service_ms")) + " | Player ms " + middle(numbers(songs, "player_ms")) + " · direkt bestätigt \(songs.count { $0["verified_inline"].bool == true })") }

        let marks = all("marked")
        title("GEMERKTE FEHLER  \(marks.count)")
        for m in marks {
            let at = seconds(m), note = dialog.first { $0["event"].string == "marked" && abs(seconds($0) - at) < 1 }
            o.append("  ── \(clock(m))  \(note?["note"].string ?? "")")
            let around = (events.filter { !["model", "marked", "window_closed"].contains($0["event"].string ?? "") } + dialog.filter { $0["event"].string != "marked" }).map { (seconds($0), $0) }.filter { $0.0 >= at - 45 && $0.0 <= at }.sorted { $0.0 < $1.0 }
            for (_, e) in around.suffix(16) {
                let rest = (e.object ?? [:]).filter { !["event", "time", "run"].contains($0.key) && !$0.value.isNull }.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.string ?? $0.value.text)" }.joined(separator: " ")
                o.append("     \(clock(e).suffix(8)) \(e["event"].string ?? "")  \(rest.clipped(220))")
            }
        }
        return o.joined(separator: "\n")
    }
}

extension Report {
    public static func streaming() -> [String] {
        let cutoff = Date().addingTimeInterval(-7*86400).ISO8601Format(.iso8601(timeZone:.current,includingFractionalSeconds:true))
        let rows: [JSON] = ["events.1.jsonl","events.jsonl"].flatMap { file in
            let raw = (try? String(contentsOf:Paths.logs.appendingPathComponent(file),encoding:.utf8)) ?? ""
            return raw.split(separator:"\n").filter { $0.contains("\"music_start\"") }.compactMap { try? JSON.parse(String($0)) }.filter { ($0["time"].string ?? "") >= cutoff && $0["ok"].bool == true }
        }
        let confirmed = rows.map { ($0["service_ms"].int ?? 0) + ($0["player_ms"].int ?? 0) }
        let audio = rows.filter { $0["signal"].string == "audio" }
        let progress = rows.filter { $0["signal"].string == "progress" }
        return ["Auftrag bis Bestätigung   " + middle(confirmed), "Vorbereitung im Player   " + middle(rows.compactMap { $0["prepare_ms"].int }),
                "Erstes Audiosignal im Player   " + middle(audio.compactMap { $0["first_signal_ms"].int }),
                "Nur Positionsfortschritt   " + middle(progress.compactMap { $0["first_signal_ms"].int }),
                "Stabilitätsprüfung   " + middle(rows.compactMap { $0["verify_ms"].int })]
    }
}
