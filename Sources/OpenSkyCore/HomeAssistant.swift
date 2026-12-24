// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

public struct HomeEntity: Sendable, Hashable {
    public var id: String
    public var name: String
    public var area: String
    public var aliases: [String]
    public var state: String
    public var attributes: [String: JSON]
    public var domain: String { String(id.prefix { $0 != "." }) }
    public var percent: Int? {
        guard state == "on", let b = attributes["brightness"]?.double else { return nil }
        return max(1, Int((b / 255 * 100).rounded()))
    }
    public var available: Bool { !["unavailable", "unknown"].contains(state) || ["scene", "script", "button"].contains(domain) }
}

/// A text socket, so the protocol can be tested without a server.
public protocol TextSocket: Sendable {
    func send(_ text: String) async throws
    func receive() async throws -> String
    func close()
}

final class WebSocket: TextSocket {
    private let task: URLSessionWebSocketTask
    init(_ url: URL) {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 10
        task = URLSession(configuration: c, delegate: NoRedirect(), delegateQueue: nil).webSocketTask(with: url)
        task.maximumMessageSize = 64_000_000
        task.resume()
    }
    func send(_ text: String) async throws { try await task.send(.string(text)) }
    func receive() async throws -> String {
        switch try await task.receive() {
        case .string(let s): s
        case .data(let d): String(decoding: d, as: UTF8.self)
        @unknown default: ""
        }
    }
    func close() { task.cancel(with: .normalClosure, reason: nil) }
}

/// Direct Home Assistant client.
///
/// It subscribes to state changes and keeps a live mirror, so reading a state costs nothing and a change
/// is confirmed the moment Home Assistant reports it instead of by polling.
public actor HomeAssistant {
    public enum State: Sendable, Equatable { case signedOut, connecting, ready, offline(String) }
    public private(set) var state: State = .signedOut
    private var socket: (any TextSocket)?
    private var loop: Task<Void, Never>?
    private var serial = 0
    private var pending: [Int: CheckedContinuation<JSON, Error>] = [:]
    private var raw: [String: (state: String, attributes: [String: JSON])] = [:]
    private var meta: [String: (name: String?, area: String, aliases: [String], hidden: Bool)] = [:]
    private var exposed: Set<String>?
    private var subscription = 0
    private var watchers: [UUID: (String) -> Void] = [:]
    private var readyWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var cachedInventory: String?
    private var url: URL?
    private let open: @Sendable (URL) -> any TextSocket
    private let token: @Sendable (URL) async throws -> String
    private let retry: Double

    public init() {
        open = { WebSocket($0) }
        token = { try await HomeAuth.shared.accessToken(for: $0) }
        retry = 1
    }
    public init(socket: @escaping @Sendable (URL) -> any TextSocket, token: @escaping @Sendable (URL) async throws -> String, retry: Double = 0.02) {
        open = socket; self.token = token; self.retry = retry
    }

    // MARK: Connection

    public func start(_ address: String) {
        stop()
        guard let u = Self.normalize(address) else { return }
        url = u
        state = .connecting
        loop = Task { [weak self] in
            var delay = self?.retry ?? 1
            while !Task.isCancelled {
                guard let self else { return }
                let clock = Stopwatch()
                do { try await self.session(u) }
                catch let e as SkyError where e.kind == .auth { await self.leave(.signedOut); return }
                catch { await self.leave(.offline(L("Home Assistant ist nicht erreichbar.", "Home Assistant cannot be reached."))) }
                if clock.ms > 30_000 { delay = self.retry }
                try? await Task.sleep(for: .seconds(delay))
                delay = min(delay * 2, 30)
            }
        }
    }
    public func stop() {
        loop?.cancel(); loop = nil
        leave(.signedOut)
    }
    private func leave(_ s: State) {
        socket?.close(); socket = nil
        let waiting = pending; pending = [:]
        for c in waiting.values { c.resume(throwing: SkyError(L("Die Verbindung zu Home Assistant ist abgebrochen. Prüfe den Zustand.", "The connection to Home Assistant dropped. Check the current state."), .offline)) }
        state = s
        let r = readyWaiters; readyWaiters = [:]
        for c in r.values { c.resume() }
    }
    public static func normalize(_ address: String) -> URL? {
        var a = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if a.isEmpty { return nil }
        if !a.contains("://") { a = "https://" + a }
        guard var c = URLComponents(string: a), let host = c.host, !host.isEmpty, ["http", "https"].contains(c.scheme) else { return nil }
        c.path = ""; c.query = nil; c.fragment = nil; c.user = nil; c.password = nil
        return c.url
    }

    private func session(_ base: URL) async throws {
        let access = try await token(base)
        var c = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        c.scheme = base.scheme == "https" ? "wss" : "ws"
        c.path = "/api/websocket"
        let s = open(c.url!)
        socket = s
        // Greeting, sign-in, then one reader for the lifetime of the socket.
        guard try JSON.parse(try await s.receive())["type"].string == "auth_required" else { throw SkyError("protocol", .offline) }
        try await s.send(JSON.object(["type": "auth", "access_token": .string(access)]).text)
        let auth = try JSON.parse(try await s.receive())
        guard auth["type"].string == "auth_ok" else { throw SkyError(L("Home Assistant hat die Anmeldung abgelehnt.", "Home Assistant rejected the sign-in."), .auth) }
        serial = 0; raw = [:]
        async let reading: Void = read(s)
        async let setup: Void = prepare()
        do { try await setup } catch { s.close(); _ = try? await reading; throw error }
        state = .ready
        let r = readyWaiters; readyWaiters = [:]
        for c in r.values { c.resume() }
        let beat = Task { [weak self] in
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(25))
                do { _ = try await self?.command(["type": "ping"], timeout: 6) } catch { s.close(); return }
            }
        }
        defer { beat.cancel() }
        try await reading
    }
    private func read(_ s: any TextSocket) async throws {
        while !Task.isCancelled { handle(try JSON.parse(try await s.receive())) }
    }
    private func prepare() async throws {
        async let areas = command(["type": "config/area_registry/list"])
        async let devices = command(["type": "config/device_registry/list"])
        async let entities = command(["type": "config/entity_registry/list"])
        async let shown = command(["type": "homeassistant/expose_entity/list"])
        let areaNames = Dictionary(((try? await areas)?.array ?? []).compactMap { a in a["area_id"].string.map { ($0, a["name"].string ?? $0) } }, uniquingKeysWith: { $1 })
        let deviceArea = Dictionary(((try? await devices)?.array ?? []).compactMap { d in d["id"].string.map { ($0, d["area_id"].string ?? "") } }, uniquingKeysWith: { $1 })
        meta = [:]
        for e in (try? await entities)?.array ?? [] {
            guard let id = e["entity_id"].string else { continue }
            let area = e["area_id"].string ?? deviceArea[e["device_id"].string ?? ""] ?? ""
            meta[id] = (e["name"].string, areaNames[area] ?? "", (e["aliases"].array ?? []).compactMap(\.string),
                        !e["hidden_by"].isNull || !e["disabled_by"].isNull)
        }
        // The person already chose what assistants may see. Respect that choice when it can be read.
        if let list = (try? await shown)?["exposed_entities"].object {
            exposed = Set(list.filter { $0.value["conversation"].bool == true }.keys)
        } else { exposed = nil }
        subscription = serial + 1
        _ = try await command(["type": "subscribe_entities"])
        for _ in 0..<100 where raw.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        cachedInventory = nil
    }
    private func command(_ body: JSON, timeout: Double = 8) async throws -> JSON {
        guard let socket else { throw SkyError(L("Home Assistant ist nicht verbunden.", "Home Assistant is not connected."), .offline) }
        serial += 1
        let id = serial
        let timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            if !Task.isCancelled { await self?.fail(id) }
        }
        defer { timer.cancel() }
        let text = body.setting("id", .int(id)).text
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                pending[id] = c
                Task { do { try await socket.send(text) } catch { self.fail(id) } }
            }
        } onCancel: { Task { await self.fail(id) } }
    }
    private func fail(_ id: Int) {
        pending.removeValue(forKey: id)?.resume(throwing: SkyError(L("Home Assistant antwortet nicht. Prüfe den Zustand.", "Home Assistant is not responding. Check the current state."), .timeout))
    }
    private func handle(_ m: JSON) {
        guard let id = m["id"].int else { return }
        switch m["type"].string {
        case "pong": pending.removeValue(forKey: id)?.resume(returning: .null)
        case "result":
            guard let c = pending.removeValue(forKey: id) else { return }
            if m["success"].bool == true { c.resume(returning: m["result"]) }
            else { c.resume(throwing: SkyError("Home Assistant: " + (m["error"]["message"].string ?? "error").clipped(160))) }
        case "event" where id == subscription: apply(m["event"])
        default: break
        }
    }
    private func apply(_ e: JSON) {
        var changed: [String] = []
        for (id, v) in e["a"].object ?? [:] {
            raw[id] = (v["s"].string ?? "unknown", v["a"].object ?? [:]); changed.append(id)
        }
        for (id, v) in e["c"].object ?? [:] {
            var cur = raw[id] ?? ("unknown", [:])
            if let s = v["+"]["s"].string { cur.state = s }
            for (k, x) in v["+"]["a"].object ?? [:] { cur.attributes[k] = x }
            for k in v["-"]["a"].array ?? [] { if let k = k.string { cur.attributes[k] = nil } }
            raw[id] = cur; changed.append(id)
        }
        for id in (e["r"].array ?? []).compactMap(\.string) { raw[id] = nil; changed.append(id) }
        if !(e["a"].object ?? [:]).isEmpty || !(e["r"].array ?? []).isEmpty { cachedInventory = nil }
        for id in changed { for w in watchers.values { w(id) } }
    }

    /// Waits briefly for a connection that is still being set up.
    public func waitUntilReady(_ seconds: Double = 3) async throws {
        if state == .connecting {
            let key = UUID()
            let timer = Task { [weak self] in try? await Task.sleep(for: .seconds(seconds)); await self?.release(key) }
            await withCheckedContinuation { readyWaiters[key] = $0 }
            timer.cancel()
        }
        switch state {
        case .ready: return
        case .signedOut: throw SkyError(L("Home Assistant ist noch nicht verbunden. Melde dich in den Einstellungen an.", "Home Assistant is not connected yet. Sign in from Settings."), .auth)
        default: throw SkyError(L("Home Assistant ist gerade nicht erreichbar.", "Home Assistant cannot be reached right now."), .offline)
        }
    }
    private func release(_ key: UUID) { readyWaiters.removeValue(forKey: key)?.resume() }

    // MARK: Mirror

    public static let controllable: Set<String> = ["light", "switch", "fan", "vacuum", "cover", "climate", "scene", "script", "input_boolean", "media_player", "lock", "humidifier"]
    static let hiddenDomains: Set<String> = ["person", "device_tracker", "camera", "alarm_control_panel", "zone", "update", "event", "conversation", "stt", "tts", "automation", "tag", "image", "notify"]

    public func entities() -> [HomeEntity] {
        raw.compactMap { id, v in
            let m = meta[id]
            let domain = String(id.prefix { $0 != "." })
            if m?.hidden == true || Self.hiddenDomains.contains(domain) { return nil }
            if let exposed, !exposed.contains(id) { return nil }
            let name = m?.name ?? v.attributes["friendly_name"]?.string ?? id
            return HomeEntity(id: id, name: name, area: m?.area ?? "", aliases: m?.aliases ?? [], state: v.state, attributes: v.attributes)
        }.sorted { ($0.area, $0.name, $0.id) < ($1.area, $1.name, $1.id) }
    }
    /// Names and rooms only. It changes rarely, so it can sit in the cached part of the prompt.
    public func inventory() -> String {
        if let cachedInventory { return cachedInventory }
        var lines: [String] = []
        let all = entities()
        for domain in Self.controllable.sorted() {
            let list = all.filter { $0.domain == domain }.prefix(60)
            if !list.isEmpty { lines.append(domain + ": " + list.map { $0.area.isEmpty ? $0.name : "\($0.name) (\($0.area))" }.joined(separator: ", ")) }
        }
        let text = lines.joined(separator: "\n")
        if state == .ready { cachedInventory = text }
        return text
    }
    /// The few live values people ask about most, short enough for every request.
    public func lightsLine() -> String {
        entities().filter { $0.domain == "light" && $0.available }.prefix(40)
            .map { e in "\(e.name) \(e.state == "on" ? (e.percent.map { "\($0)%" } ?? "on") : "off")" }.joined(separator: ", ")
    }

    // MARK: Actions

    public func resolve(_ names: [String], domains: Set<String>) throws -> [HomeEntity] {
        let all = entities().filter { domains.contains($0.domain) }
        var out: [HomeEntity] = []
        for name in names {
            let k = Self.key(name)
            guard !k.isEmpty else { continue }
            var hit = all.filter { Self.key($0.name) == k || $0.id.lowercased() == name.lowercased() || $0.aliases.contains { Self.key($0) == k } }
            // A room name addresses the lights in it. Other device types must be named.
            if hit.isEmpty { hit = all.filter { Self.key($0.area) == k && $0.domain == "light" } }
            else if hit.count > 1 {
                let kinds = Set(hit.map(\.domain))
                if kinds.count > 1, kinds.contains("light") { hit = hit.filter { $0.domain == "light" } }
                if hit.count > 1 {
                    throw SkyError(L("„\(name)“ gibt es mehrfach: ", "“\(name)” exists more than once: ") + hit.map { "\($0.name) (\($0.area.isEmpty ? $0.id : $0.area))" }.joined(separator: ", "), .ambiguous)
                }
            }
            if hit.isEmpty {
                let near = all.filter { Self.key($0.name).contains(k) || k.contains(Self.key($0.name)) }.prefix(6).map(\.name)
                let options = near.isEmpty ? all.filter { $0.domain == "light" }.prefix(12).map(\.name) : Array(near)
                throw SkyError(L("„\(name)“ gibt es nicht. Vorhanden: ", "There is no “\(name)”. Available: ") + options.joined(separator: ", "), .ambiguous)
            }
            for e in hit where !out.contains(where: { $0.id == e.id }) { out.append(e) }
        }
        if out.isEmpty { throw SkyError(L("Welches Gerät ist gemeint?", "Which device do you mean?"), .ambiguous) }
        return out
    }
    static func key(_ s: String) -> String {
        var w = s.words
        while let f = w.first, w.count > 1, ["die", "das", "der", "den", "dem", "mein", "meine", "meinen", "the", "my"].contains(f) { w.removeFirst() }
        return w.joined().folded
    }

    public func call(_ domain: String, _ service: String, _ ids: [String], _ data: [String: JSON] = [:]) async throws {
        _ = try await command(["type": "call_service", "domain": .string(domain), "service": .string(service),
                               "service_data": .object(data), "target": ["entity_id": .array(ids.map { .string($0) })]], timeout: 12)
    }

    /// Resolves as soon as every entity satisfies the check, driven by pushed updates.
    public func settle(_ ids: [String], timeout: Double = 3, _ reached: @escaping @Sendable (HomeEntity) -> Bool) async -> [HomeEntity] {
        func missing() -> [HomeEntity] { entities().filter { ids.contains($0.id) && !reached($0) } }
        if missing().isEmpty { return [] }
        let (stream, feed) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let key = UUID(), wanted = Set(ids)
        watchers[key] = { if wanted.contains($0) { feed.yield() } }
        let timer = Task { try? await Task.sleep(for: .seconds(timeout)); feed.finish() }
        defer { watchers[key] = nil; timer.cancel() }
        for await _ in stream where missing().isEmpty { return [] }
        return missing()
    }
}
