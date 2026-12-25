// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import Foundation
@testable import OpenSkyCore

/// Replies in order and records what it was asked.
actor ScriptedModel: ChatModel {
    var script: [Completion]
    private(set) var asked: [[Message]] = []
    let delay: Duration
    init(_ s: [Completion], delay: Duration = .zero) { script = s; self.delay = delay }
    func complete(_ m: [Message], tools: JSON, onText: (@Sendable (String) -> Void)?) async throws -> Completion {
        asked.append(m)
        let next = script.isEmpty ? Completion(text: "leer") : script.removeFirst()
        if delay > .zero { try await Task.sleep(for: delay) }
        if !next.text.isEmpty { onText?(next.text) }
        return next
    }
    func warm() async {}
}
func call(_ name: String, _ args: JSON = [:], id: String = UUID().uuidString) -> Completion { Completion(calls: [ToolCall(id: id, name: name, arguments: args.text)]) }

actor Box<T: Sendable> { var value: T; init(_ v: T) { value = v }; func set(_ v: T) { value = v }; func change(_ f: @Sendable (inout T) -> Void) { f(&value) } }

struct Probe: Tool {
    var name = "probe"
    var summary = "test"
    var parameters: JSON = Schema.object(["x": Schema.number(), "more": moreField, "action": Schema.text()])
    var danger: String?
    var steady = true
    let runs = Box(0)
    var body: @Sendable (JSON) async throws -> ToolOutput = { _ in .done("fertig") }
    func risk(_ a: JSON) async -> Risk { danger.map { .confirm($0) } ?? .routine }
    func repeatable(_ a: JSON) -> Bool { steady }
    func run(_ a: JSON, _ c: ToolContext) async throws -> ToolOutput { await runs.change { $0 += 1 }; return try await body(a) }
}

/// A small Home Assistant that speaks the real WebSocket messages.
final class FakeHome: TextSocket, @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [String] = [], waiting: CheckedContinuation<String, Error>?, closed = false
    private(set) var services: [JSON] = []
    private var sub = 0
    var states: [String: (String, [String: JSON])]
    var obey = true, delay = 0.01, rejects = false, exposed: [String]?
    init(_ s: [String: (String, [String: JSON])]) { states = s; push(["type": "auth_required"]) }

    private func push(_ j: JSON) {
        lock.lock()
        if let w = waiting { waiting = nil; lock.unlock(); w.resume(returning: j.text) } else { queue.append(j.text); lock.unlock() }
    }
    func receive() async throws -> String {
        try await withCheckedThrowingContinuation { c in
            lock.lock(); defer { lock.unlock() }
            if closed { c.resume(throwing: URLError(.networkConnectionLost)) } else if !queue.isEmpty { c.resume(returning: queue.removeFirst()) } else { waiting = c }
        }
    }
    func close() { lock.lock(); closed = true; let w = waiting; waiting = nil; lock.unlock(); w?.resume(throwing: URLError(.networkConnectionLost)) }
    func set(_ id: String, _ s: String, _ a: [String: JSON] = [:]) {
        lock.lock(); states[id]?.0 = s; states[id]?.1.merge(a) { $1 }; let n = sub; lock.unlock()
        push(["id": .int(n), "type": "event", "event": ["c": [id: ["+": ["s": .string(s), "a": .object(a)]]]]])
    }
    func send(_ text: String) async throws {
        let m = try JSON.parse(text), id = m["id"]
        func ok(_ r: JSON) { push(["id": id, "type": "result", "success": true, "result": r]) }
        switch m["type"].string {
        case "auth": push(["type": rejects ? "auth_invalid" : "auth_ok"])
        case "config/area_registry/list": ok([["area_id": "wz", "name": "Wohnzimmer"], ["area_id": "az", "name": "Arbeitszimmer"]])
        case "config/device_registry/list": ok([["id": "d1", "area_id": "wz"]])
        case "config/entity_registry/list": ok([["entity_id": "light.decke", "name": nil, "area_id": nil, "device_id": "d1", "aliases": ["Große Lampe"]], ["entity_id": "light.steh", "area_id": "wz"], ["entity_id": "light.tisch", "area_id": "az"], ["entity_id": "light.geheim", "hidden_by": "user"]])
        case "homeassistant/expose_entity/list":
            if let exposed { ok(["exposed_entities": .object(Dictionary(uniqueKeysWithValues: exposed.map { ($0, ["conversation": true]) }))]) }
            else { push(["id": id, "type": "result", "success": false, "error": ["message": "unauthorized"]]) }
        case "subscribe_entities":
            sub = id.int ?? 0; ok(nil)
            push(["id": id, "type": "event", "event": ["a": .object(states.mapValues { ["s": .string($0.0), "a": .object($0.1)] })]])
        case "ping": push(["id": id, "type": "pong"])
        case "call_service":
            let (obey, delay) = lock.withLock { services.append(m); return (self.obey, self.delay) }
            ok(nil)
            guard obey else { return }
            for e in m["target"]["entity_id"].array ?? [] {
                guard let e = e.string else { continue }
                let service = m["service"].string ?? "", pct = m["service_data"]["brightness_pct"].double
                Task { try? await Task.sleep(for: .seconds(delay)); self.set(e, service == "turn_off" ? "off" : "on", pct.map { ["brightness": .double(($0 * 2.55).rounded())] } ?? [:]) }
            }
        default: break
        }
    }
    static func standard() -> FakeHome {
        FakeHome(["light.decke": ("on", ["friendly_name": "Deckenlampe", "brightness": 128]), "light.steh": ("off", ["friendly_name": "Stehlampe"]),
                  "light.tisch": ("off", ["friendly_name": "Tischlampe"]), "light.geheim": ("on", ["friendly_name": "Geheim"]),
                  "switch.server": ("on", ["friendly_name": "Server"]), "sensor.temp": ("21.4", ["friendly_name": "Temperatur", "unit_of_measurement": "°C"]),
                  "person.max": ("home", ["friendly_name": "Max"])])
    }
}
func connected(_ f: FakeHome) async throws -> HomeAssistant {
    let h = HomeAssistant(socket: { _ in f }, token: { _ in "t" })
    await h.start("https://ha.example")
    try await h.waitUntilReady()
    return h
}

/// A window whose content reacts to actions.
actor FakeDesktop: Desktop {
    var app = FrontApp(name: "Safari", pid: 7)
    var shot: UISnapshot
    var log: [ScreenTool.Step] = []
    var react: @Sendable (ScreenTool.Step, inout UISnapshot) -> Void
    init(_ s: UISnapshot, _ react: @escaping @Sendable (ScreenTool.Step, inout UISnapshot) -> Void = { _, _ in }) { shot = s; self.react = react }
    func front() -> FrontApp { app }
    func snapshot(_ a: FrontApp) -> UISnapshot { looks += 1; onLook(looks, &shot); return shot }
    func window(_ a: FrontApp) -> Int { shot.place }
    /// Runs before every look, for clocks and people who switch windows.
    var looks = 0, onLook: @Sendable (Int, inout UISnapshot) -> Void = { _, _ in }
    func watch(_ f: @escaping @Sendable (Int, inout UISnapshot) -> Void) { onLook = f }
    func perform(_ s: ScreenTool.Step, on n: UINode?) -> Bool { log.append(s); react(s, &shot); return true }
    func rename(_ s: String) { app = FrontApp(name: s, pid: 7) }
    var photo: String?
    func show(_ s: String?) { photo = s }
    func picture(_ a: FrontApp) -> String? { photo }
    func edit(_ f: @Sendable (inout UISnapshot) -> Void) { f(&shot) }
}

/// An MCP server inside the process.
final class FakeMCP: MCPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var out: (@Sendable (JSON) -> Void)?, end: (@Sendable () -> Void)?
    let tools: JSON
    var calls: [JSON] = [], dieOnNext = false, silent = false
    var answer: @Sendable (String, JSON) -> JSON = { _, _ in ["content": [["type": "text", "text": "{\"ok\":true}"]]] }
    init(_ t: JSON) { tools = t }
    func start(onMessage: @escaping @Sendable (JSON) -> Void, onClose: @escaping @Sendable () -> Void) async throws { out = onMessage; end = onClose }
    func send(_ m: JSON) async throws {
        guard !m["id"].isNull else { return }
        func ok(_ r: JSON) { out?(["jsonrpc": "2.0", "id": m["id"], "result": r]) }
        switch m["method"].string {
        case "initialize": ok(["protocolVersion": "2025-06-18"])
        case "tools/list": ok(["tools": tools])
        case "tools/call":
            let die = lock.withLock { calls.append(m["params"]); let d = dieOnNext; dieOnNext = false; return d }
            if die { end?() } else if !silent { ok(answer(m["params"]["name"].string ?? "", m["params"]["arguments"])) }
        default: break
        }
    }
    func close() {}
}
