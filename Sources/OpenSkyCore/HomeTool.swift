// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

public struct HomeTool: Tool {
    let home: HomeAssistant
    public init(_ home: HomeAssistant) { self.home = home }
    public let name = "home"
    public let summary = "Smart home via Home Assistant. Lights, switches, fans, vacuums, covers, climate, scenes, scripts, sensors. targets = exact names from HOME, or a room name for all its lights. Put every device that gets the same change into one call. dim sets an absolute percent; change adjusts brightness by signed percentage points. status reads live values, including sensors by name, room or domain."
    public var parameters: JSON {
        Schema.object([
            "action": Schema.choice(["on", "off", "toggle", "dim", "change", "color", "warmth", "activate", "open", "close", "start", "dock", "temperature", "lock", "unlock", "status"]),
            "targets": Schema.list("Device names or a room"),
            "value": Schema.number("percent, points, °C, or kelvin for warmth"),
            "color": Schema.text("CSS color name in English"),
            "domain": Schema.text("status only: light, sensor, binary_sensor, climate …"),
            "more": moreField,
        ], ["action"])
    }
    public func available() async -> Bool { await home.state != .signedOut }
    public func repeatable(_ a: JSON) -> Bool {
        // Relative and state-dependent changes are still the same call each time.
        a["action"].string != "status" && a["more"].bool != true
    }

    static let domains: [String: Set<String>] = [
        "on": ["light", "switch", "fan", "input_boolean", "media_player", "humidifier", "climate"], "off": ["light", "switch", "fan", "input_boolean", "media_player", "humidifier", "climate"],
        "toggle": ["light", "switch", "fan", "input_boolean"], "dim": ["light"], "change": ["light"], "color": ["light"], "warmth": ["light"],
        "activate": ["scene", "script"], "open": ["cover"], "close": ["cover"], "start": ["vacuum"], "dock": ["vacuum"],
        "temperature": ["climate"], "lock": ["lock"], "unlock": ["lock"],
    ]
    public func risk(_ a: JSON) async -> Risk {
        let action = a["action"].string ?? ""
        let names = (a["targets"].array ?? []).compactMap(\.string)
        guard action != "status", let d = Self.domains[action] else { return .routine }
        // Without the device list nobody can tell a lamp from a front door.
        guard (try? await home.waitUntilReady()) != nil else { return .confirm(names.joined(separator: ", ") + " · " + Self.label(action, a["value"].int, nil)) }
        guard let hit = try? await home.resolve(names, domains: d) else { return .routine }
        // A plug can power anything from a lamp to a server, and doors are physical security.
        let careful = hit.filter { ["switch", "lock"].contains($0.domain) || ($0.domain == "cover" && ["garage", "door", "gate"].contains($0.attributes["device_class"]?.string ?? "")) }
        if careful.isEmpty { return .routine }
        return .confirm(careful.map(\.name).joined(separator: ", ") + " · " + Self.label(action, a["value"].int, nil))
    }
    static func label(_ action: String, _ value: Int?, _ color: String?) -> String {
        switch action {
        case "on": L("an", "on")
        case "off": L("aus", "off")
        case "toggle": L("umgeschaltet", "toggled")
        case "dim": "\(value ?? 0) %"
        case "change": (value ?? 0) >= 0 ? L("heller", "brighter") : L("dunkler", "dimmer")
        case "color": color ?? ""
        case "warmth": "\(value ?? 0) K"
        case "activate": L("gestartet", "started")
        case "open": L("öffnen", "open")
        case "close": L("schließen", "close")
        case "start": L("läuft", "running")
        case "dock": L("fährt zurück", "returning")
        case "temperature": "\(value ?? 0) °C"
        case "lock": L("abschließen", "lock")
        case "unlock": L("aufschließen", "unlock")
        default: action
        }
    }

    public func run(_ a: JSON, _ context: ToolContext) async throws -> ToolOutput {
        try await home.waitUntilReady()
        let action = a["action"].string ?? ""
        let names = (a["targets"].array ?? []).compactMap(\.string)
        if action == "status" { return try await status(names, a["domain"].string) }
        guard let domains = Self.domains[action] else { throw SkyError("Unknown action", .invalid) }
        let value = a["value"].int, color = a["color"].string
        if ["dim", "change", "warmth", "temperature"].contains(action), value == nil { throw SkyError("value is required for \(action)", .invalid) }
        if action == "dim", !(0...100).contains(value!) { throw SkyError("value must be 0 to 100", .invalid) }
        if action == "warmth", !(1500...9000).contains(value!) { throw SkyError("value must be kelvin", .invalid) }
        if action == "temperature", !(5...35).contains(value!) { throw SkyError("value must be 5 to 35 °C", .invalid) }
        if action == "color", color == nil { throw SkyError("color is required", .invalid) }
        let found = try await home.resolve(names, domains: domains)
        let usable = found.filter(\.available)
        let lost = found.filter { !$0.available }.map(\.name)
        guard !usable.isEmpty else { throw SkyError(L("Nicht erreichbar: ", "Not reachable: ") + lost.joined(separator: ", ")) }

        // One request per domain keeps rooms in step.
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (domain, list) in Dictionary(grouping: usable, by: \.domain) {
                let ids = list.map(\.id)
                group.addTask { try await send(action, domain, ids, list, value, color) }
            }
            try await group.waitForAll()
        }
        let before = Dictionary(usable.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        let missed = await home.settle(usable.map(\.id)) { Self.reached($0, action, value, before[$0.id]) }
        let label = Self.label(action, value, color)
        if !missed.isEmpty {
            throw SkyError(L("Nicht bestätigt: ", "Not confirmed: ") + missed.map { "\($0.name) (\($0.state))" }.joined(separator: ", "))
        }
        let title = usable.count > 3 ? L("\(usable.count) Geräte", "\(usable.count) devices") : usable.map(\.name).joined(separator: ", ")
        if !lost.isEmpty { return ToolOutput("ok: \(title) \(label). Not reachable: \(lost.joined(separator: ", "))", summary: title) }
        return .done("\(title) · \(label)")
    }
    private func send(_ action: String, _ domain: String, _ ids: [String], _ list: [HomeEntity], _ value: Int?, _ color: String?) async throws {
        switch action {
        case "on": try await home.call(domain, "turn_on", ids)
        case "off": try await home.call(domain, "turn_off", ids)
        case "toggle": try await home.call(domain, "toggle", ids)
        case "dim": try await value == 0 ? home.call("light", "turn_off", ids) : home.call("light", "turn_on", ids, ["brightness_pct": .int(value!)])
        case "change":
            try await withThrowingTaskGroup(of: Void.self) { g in
                for e in list {
                    let goal = min(100, max(1, (e.percent ?? 0) + value!))
                    if e.percent == nil && value! < 0 { continue }
                    g.addTask { try await home.call("light", "turn_on", [e.id], ["brightness_pct": .int(goal)]) }
                }
                try await g.waitForAll()
            }
        case "color": try await home.call("light", "turn_on", ids, ["color_name": .string(color!.lowercased().replacingOccurrences(of: " ", with: ""))])
        case "warmth": try await home.call("light", "turn_on", ids, ["color_temp_kelvin": .int(value!)])
        case "activate": try await home.call(domain, "turn_on", ids)
        case "open": try await home.call("cover", "open_cover", ids)
        case "close": try await home.call("cover", "close_cover", ids)
        case "start": try await home.call("vacuum", "start", ids)
        case "dock": try await home.call("vacuum", "return_to_base", ids)
        case "temperature": try await home.call("climate", "set_temperature", ids, ["temperature": .int(value!)])
        case "lock": try await home.call("lock", "lock", ids)
        case "unlock": try await home.call("lock", "unlock", ids)
        default: break
        }
    }
    static func reached(_ e: HomeEntity, _ action: String, _ value: Int?, _ before: HomeEntity?) -> Bool {
        switch action {
        case "on": return ["climate", "media_player"].contains(e.domain) ? e.state != "off" : e.state == "on"
        case "off": return ["off", "standby"].contains(e.state)
        case "toggle": return e.state != before?.state
        case "dim": return value == 0 ? e.state == "off" : e.state == "on" && (e.percent == nil || abs(e.percent! - value!) <= 2)
        case "change":
            guard let old = before?.percent else { return value! < 0 || e.state == "on" }
            return abs((e.percent ?? 0) - min(100, max(1, old + value!))) <= 2
        case "color", "warmth": return e.state == "on"
        case "open": return ["open", "opening"].contains(e.state)
        case "close": return ["closed", "closing"].contains(e.state)
        case "start": return e.state == "cleaning"
        case "dock": return ["docked", "returning"].contains(e.state)
        case "temperature": return e.attributes["temperature"]?.double.map { abs($0 - Double(value!)) < 0.6 } ?? true
        case "lock": return ["locked", "locking"].contains(e.state)
        case "unlock": return ["unlocked", "unlocking"].contains(e.state)
        default: return true
        }
    }
    private func status(_ names: [String], _ domain: String?) async throws -> ToolOutput {
        let all = await home.entities()
        let keys = names.map(HomeAssistant.key)
        var rows = all.filter { e in
            (domain == nil || e.domain == domain!.lowercased()) &&
            (keys.isEmpty || keys.contains { k in
                let n = HomeAssistant.key(e.name), r = HomeAssistant.key(e.area)
                return n == k || r == k || (k.count > 2 && (n.contains(k) || (!r.isEmpty && k.contains(r)))) || e.aliases.contains { HomeAssistant.key($0) == k }
            })
        }
        if domain == nil && keys.isEmpty { rows = rows.filter { HomeAssistant.controllable.contains($0.domain) } }
        if rows.isEmpty { return ToolOutput("No matching device. Domains: " + Set(all.map(\.domain)).sorted().joined(separator: ", ")) }
        let text = rows.prefix(60).map { e in
            let unit = e.attributes["unit_of_measurement"]?.string.map { " " + $0 } ?? ""
            let extra = e.percent.map { " \($0)%" } ?? e.attributes["current_temperature"]?.double.map { " \($0)°" } ?? ""
            return "\(e.name)\(e.area.isEmpty ? "" : " (\(e.area))"): \(e.state)\(unit)\(extra)"
        }.joined(separator: "\n")
        return ToolOutput(text)
    }
}
