// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Synchronization

public struct MCPTool: Sendable, Codable, Hashable {
    public var name: String
    public var description: String
    public var schema: JSON
    public var readOnly: Bool?
    public var destructive: Bool?
    public init(name: String, description: String, schema: JSON, readOnly: Bool? = nil, destructive: Bool? = nil) {
        self.name = name; self.description = description; self.schema = schema; self.readOnly = readOnly; self.destructive = destructive
    }
}

public struct MCPResult: Sendable, Equatable {
    public var text: String
    public var isError: Bool
    /// data: URL of the first picture in the answer.
    public var image: String?
    var structured: JSON?
    public init(text: String, isError: Bool, image: String? = nil) { self.text = text; self.isError = isError; self.image = image }
    public var json: JSON { (try? JSON.parse(text)) ?? .string(text) }
}

protocol MCPTransport: Sendable {
    func start(onMessage: @escaping @Sendable (JSON) -> Void, onClose: @escaping @Sendable () -> Void) async throws
    func send(_ message: JSON) async throws
    func close()
}

/// One long-lived connection to an MCP server. Starting a server costs 60–700 ms, a call on an open one often under 5 ms,
/// so connections stay open and are re-established on demand.
public actor MCPClient {
    public enum State: Sendable, Equatable { case idle, connecting, ready, failed(String) }
    public nonisolated let config: ServerConfig
    public private(set) var state: State = .idle
    public private(set) var tools: [MCPTool] = []
    private var transport: (any MCPTransport)?
    private var pending: [Int: CheckedContinuation<JSON, Error>] = [:]
    private var serial = 0
    private var generation = 0
    private var starting: Task<Void, Error>?
    private let makeTransport: @Sendable (ServerConfig) throws -> any MCPTransport

    public init(_ config: ServerConfig) {
        self.config = config
        makeTransport = { c in
            let c = try c.unsealed()
            if let u = c.url { return try HTTPTransport(url: u, secret: c.headersSecret) }
            return try StdioTransport(c)
        }
    }
    init(_ config: ServerConfig, transport: @escaping @Sendable (ServerConfig) throws -> any MCPTransport) {
        self.config = config; makeTransport = transport
    }

    public func connect() async throws {
        if state == .ready { return }
        if let starting { return try await starting.value }
        let t = Task { try await self.open() }
        starting = t
        defer { starting = nil }
        try await t.value
    }

    private func open() async throws {
        state = .connecting
        generation += 1
        let mine = generation
        do {
            let t = try makeTransport(config)
            transport = t
            try await t.start(onMessage: { [weak self] m in Task { await self?.receive(m, mine) } },
                              onClose: { [weak self] in Task { await self?.closed(mine) } })
            _ = try await ask("initialize", ["protocolVersion": "2025-06-18", "capabilities": [:],
                                             "clientInfo": ["name": "OpenSky", "version": .string(OpenSky.version)]], timeout: 12)
            try await t.send(["jsonrpc": "2.0", "method": "notifications/initialized"])
            var all: [MCPTool] = [], cursor: JSON = .null
            for _ in 0..<20 {
                let r = try await ask("tools/list", cursor.isNull ? [:] : ["cursor": cursor], timeout: 12)
                for t in r["tools"].array ?? [] {
                    guard let n = t["name"].string else { continue }
                    all.append(MCPTool(name: n, description: t["description"].string ?? "", schema: t["inputSchema"],
                                       readOnly: t["annotations"]["readOnlyHint"].bool, destructive: t["annotations"]["destructiveHint"].bool))
                }
                cursor = r["nextCursor"]
                if cursor.string?.isEmpty ?? true { break }
            }
            tools = all
            state = .ready
        } catch {
            let text = (error as? SkyError)?.text ?? L("Verbindung fehlgeschlagen.", "Connection failed.")
            drop(SkyError(text, .offline))
            state = .failed(text)
            throw SkyError("\(config.name): \(text)", .offline)
        }
    }

    /// `replaySafe` marks reads. A change is never sent twice, because the first one may have worked.
    public func call(_ tool: String, _ args: JSON, timeout: Double = 20, replaySafe: Bool = false) async throws -> MCPResult {
        try await connect()
        do { return try await once(tool, args, timeout) }
        catch let e as SkyError where e.kind == .offline && (replaySafe || e == .expired) {
            try await connect()
            return try await once(tool, args, timeout)
        }
    }
    private func once(_ tool: String, _ args: JSON, _ timeout: Double) async throws -> MCPResult {
        let r = try await ask("tools/call", ["name": .string(tool), "arguments": args.isNull ? [:] : args], timeout: timeout)
        var text = (r["content"].array ?? []).compactMap { $0["type"].string == "text" ? $0["text"].string : nil }.joined(separator: "\n")
        if text.isEmpty, !r["structuredContent"].isNull { text = r["structuredContent"].text }
        let image = (r["content"].array ?? []).first { $0["type"].string == "image" }?["data"].string.flatMap(Picture.link(base64:))
        if text.isEmpty, image != nil { text = "The service returned this picture." }
        var result = MCPResult(text: text, isError: r["isError"].bool ?? false, image: image)
        if !r["structuredContent"].isNull { result.structured = r["structuredContent"] }
        return result
    }

    public func disconnect() {
        drop(SkyError(L("Verbindung beendet.", "Connection closed."), .offline))
        state = .idle
    }

    private func ask(_ method: String, _ params: JSON, timeout: Double) async throws -> JSON {
        guard let transport else { throw SkyError(L("Nicht verbunden.", "Not connected."), .offline) }
        serial += 1
        let id = serial, mine = generation
        let timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            if !Task.isCancelled { await self?.expire(id) }
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                pending[id] = c
                Task {
                    do { try await transport.send(["jsonrpc": "2.0", "id": .int(id), "method": .string(method), "params": params]) }
                    catch let e as SkyError where e == .expired { self.fail(id, e); self.closed(mine) }
                    catch { self.fail(id, SkyError(L("\(self.config.name) ist nicht erreichbar.", "\(self.config.name) cannot be reached."), .offline)) }
                }
            }
        } onCancel: { Task { await self.fail(id, CancellationError()) } }
    }
    private func expire(_ id: Int) {
        fail(id, SkyError(L("\(config.name) antwortet zu langsam. Prüfe den Zustand, bevor du es wiederholst.",
                            "\(config.name) is too slow. Check the current state before repeating."), .timeout))
    }
    private func fail(_ id: Int, _ e: Error) { pending.removeValue(forKey: id)?.resume(throwing: e) }

    private func receive(_ m: JSON, _ g: Int) {
        guard g == generation else { return }
        if m["method"].string != nil {
            guard !m["id"].isNull, let transport else { return }
            let reply: JSON = m["method"].string == "ping"
                ? ["jsonrpc": "2.0", "id": m["id"], "result": [:]]
                : ["jsonrpc": "2.0", "id": m["id"], "error": ["code": -32601, "message": "Unsupported"]]
            Task { try? await transport.send(reply) }
            return
        }
        guard let id = m["id"].int, let c = pending.removeValue(forKey: id) else { return }
        if m["error"].object != nil {
            c.resume(throwing: SkyError("\(config.name): " + (m["error"]["message"].string ?? "error").clipped(180)))
        } else { c.resume(returning: m["result"]) }
    }
    private func closed(_ g: Int) {
        guard g == generation else { return }
        drop(SkyError(L("\(config.name) hat die Verbindung beendet.", "\(config.name) closed the connection."), .offline))
        state = .idle
    }
    private func drop(_ e: SkyError) {
        generation += 1
        transport?.close()
        transport = nil
        let waiting = pending
        pending = [:]
        for c in waiting.values { c.resume(throwing: e) }
    }
}

/// Runs a local server as a child process and speaks newline-delimited JSON.
final class StdioTransport: MCPTransport {
    private let process = Process()
    private let input = Pipe(), output = Pipe()
    private let writer = DispatchQueue(label: "opensky.mcp.write")
    private let done = Mutex(false)
    /// The running children. The app has one list. A test can bring its own, so that others do not end its processes.
    final class Children: Sendable { let alive = Mutex<[ObjectIdentifier: Process]>([:]) }
    @TaskLocal static var children = Children()
    private let family = StdioTransport.children
    /// Ends every child before the app quits. Nothing may outlive it.
    static func reap() async {
        let family = children, all = family.alive.withLock { Array($0.values) }
        for i in 0..<20 where all.contains(where: \.isRunning) {
            if i == 4 { for p in all where p.isRunning { p.terminate() } }
            if i == 14 { for p in all where p.isRunning { kill(p.processIdentifier, SIGKILL) } }
            try? await Task.sleep(for: .milliseconds(50))
        }
        family.alive.withLock { $0 = $0.filter { $0.value.isRunning } }
    }

    init(_ c: ServerConfig) throws {
        guard let command = c.command, let path = Self.locate(command) else {
            throw SkyError(L("Das Programm „\(c.command ?? "?")“ wurde nicht gefunden.", "The program “\(c.command ?? "?")” was not found."), .invalid)
        }
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = c.args ?? []
        var env = ProcessInfo.processInfo.environment
        env["OPENROUTER_API_KEY"] = nil
        env["PATH"] = Self.searchPath.joined(separator: ":")
        env.merge(c.env ?? [:]) { $1 }
        if let n = c.envSecret, let d = Secrets.read(n)?.data(using: .utf8), let more = try? JSONDecoder().decode([String: String].self, from: d) { env.merge(more) { $1 } }
        process.environment = env
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
    }
    /// Apps started from Finder do not inherit the shell path.
    static let searchPath = ["/opt/homebrew/bin", "/usr/local/bin", NSHomeDirectory() + "/.local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
    static func locate(_ command: String) -> String? {
        if command.hasPrefix("/") { return FileManager.default.isExecutableFile(atPath: command) ? command : nil }
        return searchPath.map { $0 + "/" + command }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    func start(onMessage: @escaping @Sendable (JSON) -> Void, onClose: @escaping @Sendable () -> Void) async throws {
        try process.run()
        // A server that died must not take the app down with a broken pipe.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        let key = ObjectIdentifier(process)
        family.alive.withLock { $0[key] = process }
        let handle = output.fileHandleForReading
        Thread.detachNewThread {
            var buffer = Data()
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let i = buffer.firstIndex(of: 10) {
                    let line = buffer[buffer.startIndex..<i]
                    if let m = try? JSON.parse(Data(line)) { onMessage(m) }
                    buffer.removeSubrange(buffer.startIndex...i)
                }
                if buffer.count > 32_000_000 { break }
            }
            onClose()
        }
    }
    func send(_ message: JSON) async throws {
        var d = message.data
        d.append(10)
        let handle = input.fileHandleForWriting, payload = d
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            writer.async {
                do { try handle.write(contentsOf: payload); c.resume() } catch { c.resume(throwing: error) }
            }
        }
    }
    func close() {
        guard done.withLock({ let was = $0; $0 = true; return !was }) else { return }
        let p = process, h = input.fileHandleForWriting, family = family
        writer.async { try? h.close() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { if p.isRunning { p.terminate() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { if p.isRunning { kill(p.processIdentifier, SIGKILL) }; family.alive.withLock { $0[ObjectIdentifier(p)] = nil } } }
    }
}

/// Streamable HTTP. Header secrets come from the keychain.
final class HTTPTransport: MCPTransport {
    private let url: URL
    private let headers: [String: String]
    private let session: URLSession
    private let sessionID = Mutex<String?>(nil)
    private let sink = Mutex<(@Sendable (JSON) -> Void)?>(nil)
    private let ended = Mutex<(@Sendable () -> Void)?>(nil)

    init(url: String, secret: String?, transient: [String:String] = [:]) throws {
        guard let u = URL(string: url), let host = u.host() else { throw SkyError(L("Ungültige Serveradresse.", "Invalid server address."), .invalid) }
        guard u.scheme == "https" || ["localhost", "127.0.0.1", "::1"].contains(host) else {
            throw SkyError(L("Entfernte Server brauchen https.", "Remote servers need https."), .invalid)
        }
        self.url = u
        var h = transient
        if let secret {
            guard let raw = Secrets.read(secret), let o = try? JSON.parse(raw).object else {
                throw SkyError(L("Die Anmeldung fehlt. Importiere den Server neu.", "Sign-in is missing. Import the server again."), .auth)
            }
            for (k, v) in o { h[k] = v.string }
        }
        headers = h
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 60
        c.urlCache = nil
        session = URLSession(configuration: c, delegate: NoRedirect(), delegateQueue: nil)
    }
    func start(onMessage: @escaping @Sendable (JSON) -> Void, onClose: @escaping @Sendable () -> Void) async throws { sink.withLock { $0 = onMessage }; ended.withLock { $0 = onClose } }
    func send(_ message: JSON) async throws {
        do { try await post(message) } catch {
            // Start over with a new session next time instead of failing forever.
            if !Task.isCancelled, error as? SkyError != .expired { ended.withLock { $0 }?() }
            throw error
        }
    }
    private func post(_ message: JSON) async throws {
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.httpBody = message.data
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        r.setValue("2025-06-18", forHTTPHeaderField: "MCP-Protocol-Version")
        if let id = sessionID.withLock({ $0 }) { r.setValue(id, forHTTPHeaderField: "Mcp-Session-Id") }
        let (bytes, response) = try await session.bytes(for: r)
        // 404 means the session is gone and the request was not processed.
        if (response as? HTTPURLResponse)?.statusCode == 404, sessionID.withLock({ $0 }) != nil { throw SkyError.expired }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw SkyError("HTTP", .offline) }
        if let id = http.value(forHTTPHeaderField: "Mcp-Session-Id") { sessionID.withLock { $0 = id } }
        let deliver = sink.withLock { $0 }
        if http.value(forHTTPHeaderField: "Content-Type")?.contains("event-stream") == true {
            let wanted = message["id"]
            for try await line in bytes.lines where line.hasPrefix("data:") {
                guard let m = try? JSON.parse(String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)) else { continue }
                deliver?(m)
                if !wanted.isNull, m["id"] == wanted { return }
            }
        } else {
            var d = Data()
            for try await b in bytes { d.append(b); if d.count > 16_000_000 { throw SkyError("size", .offline) } }
            if !d.isEmpty, let m = try? JSON.parse(d) { deliver?(m) }
        }
    }
    func close() { session.invalidateAndCancel() }
}

extension SkyError { static let expired = SkyError("session expired", .offline) }
extension ServerConfig {
    /// Fills in the launch details that were moved to the keychain because they contain credentials.
    func unsealed() throws -> ServerConfig {
        guard let n = launchSecret else { return self }
        guard let raw = Secrets.read(n), let j = try? JSON.parse(raw) else { throw SkyError(L("Die Anmeldung fehlt. Importiere den Server neu.", "Sign-in is missing. Import the server again."), .auth) }
        var c = self
        if let a = j["args"].array { c.args = a.compactMap(\.string) }
        if let u = j["url"].string { c.url = u }
        return c
    }
}
