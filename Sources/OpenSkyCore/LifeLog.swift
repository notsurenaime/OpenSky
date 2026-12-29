// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Only grouped minutes, never SQL, raw events, locations, URLs or window titles.
public enum LifeLog {
    public static let groups = ["app", "category", "device", "hour", "day"]
    public static func day(_ date: Date) -> String {
        formatter().string(from: date)
    }
    private static func formatter() -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Europe/Berlin")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }
    static func arguments(_ date: String, _ days: Int, _ group: String) throws -> JSON {
        let f = formatter()
        guard groups.contains(group), (1...31).contains(days), let start = f.date(from: date), day(start) == date else {
            throw SkyError("Ungültige Zeitspanne oder Gruppierung.", .invalid)
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = f.timeZone
        let end = cal.date(byAdding: .day, value: days, to: start)!
        return ["start": .string(date), "end": .string(day(end)), "top": 15, "group_by": .string(group)]
    }
    static func decode(_ data: JSON) throws -> [String] {
        guard let rows = data.array ?? data["result"].array else { throw SkyError("Unbekanntes Lifelog-Format.") }
        return try rows.prefix(15).map { r in
            guard let minutes = r["minutes"].double, minutes.isFinite, minutes >= 0, minutes < 1e7 else {
                throw SkyError("Unbekanntes Zeitformat.")
            }
            let key = r["key"].string ?? r["key"].int.map(String.init) ?? "–"
            let device = r["device"].string.map { " · " + $0.clipped(35) } ?? ""
            return "\(key.clipped(70))\(device)   \(minutes.formatted(.number.precision(.fractionLength(0...1)))) min"
        }
    }
    public static func usage(_ date: String, days: Int = 1, group: String = "app") async throws -> [String] {
        let args = try arguments(date, days, group)
        guard Settings.current.lifeEnabled else { throw SkyError("Lifelog ist aus.", .declined) }
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/config.toml")
        guard let s = try? String(contentsOf: url, encoding: .utf8),
            let found = Importer.codex(s).first(where: { $0.id == "lifelog" }),
            let endpoint = found.config.url, endpoint.hasPrefix("https://")
        else { throw SkyError("Lifelog in Codex nicht gefunden.") }
        let client = MCPClient(found.config) { _ in try HTTPTransport(url: endpoint, secret: nil, transient: found.headers) }
        let result: MCPResult
        do {
            try Task.checkCancellation()
            result = try await client.call("time_usage", args, timeout: 10, replaySafe: true)
        } catch {
            await client.disconnect()
            throw SkyError("Lifelog nicht erreichbar. Verbindung und Anmeldung prüfen.", .offline)
        }
        await client.disconnect()
        try Task.checkCancellation()
        guard Settings.current.lifeEnabled, !result.isError else { throw SkyError("Abfrage nicht verfügbar.") }
        if let values = try? decode(result.structured ?? result.json) { return values }
        let lines = result.text.split(separator: "\n").compactMap { try? JSON.parse(String($0)) }
        guard !lines.isEmpty, lines.allSatisfy({ $0.object != nil }) else { throw SkyError("Unbekanntes Lifelog-Format.") }
        return try decode(.array(lines))
    }
}
struct LifeTool: Tool {
    let name = "lifelog"
    let summary =
        "Personal active screen time by app, category, device, hour or day. Start date in Berlin, 1–31 days. Only for explicit questions about personal usage."
    var parameters: JSON {
        Schema.object(
            ["start": Schema.text("YYYY-MM-DD"), "days": Schema.number(), "group": Schema.choice(LifeLog.groups)], ["start", "group"])
    }
    func available() async -> Bool { Settings.current.lifeEnabled }
    func risk(_ a: JSON) async -> Risk {
        .confirm(
            "Lifelog ab \(a["start"].string ?? "") für \(a["days"].int ?? 1) Tag(e) nach \(a["group"].string ?? "") zusammenfassen und ans Modell senden?"
        )
    }
    func run(_ a: JSON, _ x: ToolContext) async throws -> ToolOutput {
        let rows = try await LifeLog.usage(a["start"].string ?? "", days: a["days"].int ?? 1, group: a["group"].string ?? "")
        return ToolOutput(rows.isEmpty ? "Keine Daten" : rows.joined(separator: "\n"))
    }
}
