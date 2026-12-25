// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Owns every MCP connection. Servers with a role stay open; the rest start when first needed.
public actor Connections {
    public struct Health: Sendable, Identifiable, Equatable {
        public var id: String, title: String, state: MCPClient.State, tools: Int, role: String?, enabled: Bool
    }
    private var clients: [String: MCPClient] = [:]
    private var order: [ServerConfig] = []
    private var index: [String: [MCPTool]] = [:]
    private var keepAlive: Task<Void, Never>?
    private let cacheURL: URL?
    private let make: @Sendable (ServerConfig) -> MCPClient

    public init(cache: URL? = Paths.support.appendingPathComponent("tools-cache.json"), make: @escaping @Sendable (ServerConfig) -> MCPClient = { MCPClient($0) }) {
        cacheURL = cache
        self.make = make
        if let cache, let d = try? Data(contentsOf: cache), let i = try? JSONDecoder().decode([String: [MCPTool]].self, from: d) { index = i }
    }

    public func configure(_ servers: [ServerConfig]) async {
        for (id, c) in clients where servers.first(where: { $0.id == id }) != c.config || !c.config.isEnabled {
            await c.disconnect()
            clients[id] = nil
        }
        order = servers
        for s in servers where s.isEnabled && clients[s.id] == nil { clients[s.id] = make(s) }
        index = index.filter { id, _ in servers.contains { $0.id == id } }
        keepAlive?.cancel()
        keepAlive = Task { [weak self] in
            // First run learns every catalogue once. Later starts only touch the fast paths.
            await self?.warm()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(45))
                if Task.isCancelled { return }
                await self?.refreshRoles()
            }
        }
    }
    private func warm() async {
        await refreshRoles()
        await withTaskGroup(of: Void.self) { g in
            for (id, c) in clients where index[id] == nil { g.addTask { _ = try? await self.learn(c) } }
        }
    }
    private func refreshRoles() async {
        await withTaskGroup(of: Void.self) { g in
            for c in clients.values where c.config.role != nil { g.addTask { _ = try? await self.learn(c) } }
        }
    }
    @discardableResult
    private func learn(_ c: MCPClient) async throws -> [MCPTool] {
        try await c.connect()
        let t = await c.tools
        if index[c.config.id] != t {
            index[c.config.id] = t
            if let cacheURL, let d = try? JSONEncoder().encode(index) { try? Paths.write(d, to: cacheURL) }
        }
        return t
    }
    public func reconnect(_ id: String) async throws { if let c = clients[id] { await c.disconnect(); try await learn(c) } }
    public func shutdown() async { keepAlive?.cancel(); for c in clients.values { await c.disconnect() }; await StdioTransport.reap() }

    public func hasRole(_ role: String) -> Bool { order.contains { $0.role == role && $0.isEnabled } }
    public func call(role: String, _ tool: String, _ args: JSON, timeout: Double = 20, read: Bool = false) async throws -> MCPResult {
        guard let s = order.first(where: { $0.role == role && $0.isEnabled }), let c = clients[s.id] else {
            throw SkyError(L("Dafür ist noch keine Verbindung eingerichtet.", "No connection is set up for this yet."), .offline)
        }
        return try await c.call(tool, args, timeout: timeout, replaySafe: read)
    }
    public func health() async -> [Health] {
        var out: [Health] = []
        for s in order {
            let st = await clients[s.id]?.state ?? .idle
            out.append(Health(id: s.id, title: s.name, state: st, tools: index[s.id]?.count ?? 0, role: s.role, enabled: s.isEnabled))
        }
        return out
    }

    // MARK: Long tail

    /// "server/tool" entries, found by word overlap. No embeddings and no network needed.
    public func search(_ query: String, limit: Int = 8) -> [(id: String, tool: MCPTool)] {
        let q = Set(query.words.filter { $0.count > 2 }.map(\.folded))
        guard !q.isEmpty else { return [] }
        var scored: [(Double, String, MCPTool)] = []
        for s in order where s.isEnabled {
            let server = Set((s.id + " " + s.name).words.map(\.folded))
            for t in index[s.id] ?? [] {
                let name = t.name.replacingOccurrences(of: "_", with: " ").words.map(\.folded), text = Set(t.description.words.map(\.folded))
                var score = 0.0
                for w in q {
                    if name.contains(w) { score += 4 } else if name.contains(where: { $0.hasPrefix(w) || w.hasPrefix($0) && $0.count > 3 }) { score += 2.5 }
                    if text.contains(w) { score += 1.2 } else if w.count > 4, text.contains(where: { $0.hasPrefix(w) || ($0.count > 4 && w.hasPrefix($0)) }) { score += 0.7 }
                    if server.contains(w) { score += 2 }
                }
                if score > 0 { scored.append((score / (1 + Double(name.count) * 0.06), s.id + "/" + t.name, t)) }
            }
        }
        return scored.sorted { ($0.0, $1.1) > ($1.0, $0.1) }.prefix(limit).map { ($0.1, $0.2) }
    }
    public func tool(_ id: String) -> MCPTool? {
        guard let i = id.firstIndex(of: "/") else { return nil }
        return index[String(id[..<i])]?.first { $0.name == id[id.index(after: i)...] }
    }
    public func call(id: String, _ args: JSON) async throws -> MCPResult {
        guard let i = id.firstIndex(of: "/"), let c = clients[String(id[..<i])], let t = tool(id) else {
            throw SkyError("Unknown tool \(id). Use find_tools first.", .invalid)
        }
        return try await c.call(t.name, args, timeout: 45, replaySafe: t.readOnly == true)
    }
    /// One line per server for the prompt.
    public func overview() -> String {
        order.filter { $0.isEnabled && !(index[$0.id] ?? []).isEmpty }.map { s in
            let t = index[s.id] ?? []
            return "\(s.name): " + t.prefix(14).map(\.name).joined(separator: ", ") + (t.count > 14 ? " … (\(t.count))" : "")
        }.joined(separator: "\n")
    }
}

public struct FindTools: Tool {
    let c: Connections
    public init(_ c: Connections) { self.c = c }
    public let name = "find_tools"
    public let summary = "Search every connected service listed under CONNECTIONS for a capability the other tools lack. Returns tool ids with their arguments. Then call use_tool."
    public var parameters: JSON { Schema.object(["query": Schema.text("Service and task in a few English or German keywords")], ["query"]) }
    public func run(_ a: JSON, _ x: ToolContext) async throws -> ToolOutput {
        let hits = await c.search(a["query"].string ?? "")
        if hits.isEmpty { return ToolOutput("No tool matches. Try other keywords or tell the person it is not available.") }
        return ToolOutput(hits.map { h in
            let props = (h.tool.schema["properties"].object ?? [:]).sorted { $0.key < $1.key }.prefix(24).map { k, v in
                k + ":" + (v["enum"].array.map { $0.prefix(40).map(\.text).joined(separator: "|") } ?? v["type"].string ?? "any")
            }.joined(separator: ", ")
            let req = (h.tool.schema["required"].array ?? []).compactMap(\.string).joined(separator: ",")
            return "\(h.id) — \(h.tool.description.clipped(260))\n  args {\(props)} required [\(req)]"
        }.joined(separator: "\n"))
    }
}

public struct UseTool: Tool {
    let c: Connections
    public init(_ c: Connections) { self.c = c }
    public let name = "use_tool"
    public let summary = "Call a tool returned by find_tools."
    public var parameters: JSON { Schema.object(["id": Schema.text("server/tool"), "args": ["type": "object"]], ["id"]) }
    static let reading = ["get", "list", "read", "search", "find", "status", "show", "describe", "overview", "summary", "count", "lookup", "current", "history", "stats"]
    static let writing: Set<String> = ["delete", "remove", "set", "update", "create", "write", "send", "replace", "run", "exec", "execute", "add", "post", "put", "drop", "insert", "move", "clear", "reset", "start", "stop", "play", "buy", "pay", "sql", "eval", "upload", "publish", "and"]
    public func risk(_ a: JSON) async -> Risk {
        let id = a["id"].string ?? ""
        guard let t = await c.tool(id) else { return .routine }
        if t.readOnly == true { return .routine }
        let words = t.name.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ").words
        if t.readOnly == nil, t.destructive != true, let f = words.first, Self.reading.contains(f), Self.writing.isDisjoint(with: words) { return .routine }
        // Anything that may change an outside service is shown before it runs.
        // Every field gets its own line, short ones first, so a long text can never hide the recipient.
        let lines = (a["args"].object ?? [:]).map { ($0.key, $0.value.string ?? $0.value.text) }.sorted { ($0.1.count, $0.0) < ($1.1.count, $1.0) }
            .map { "\($0.0): " + ($0.1.count > 160 ? $0.1.replacingOccurrences(of: "\n", with: " ").clipped(160) + " (\($0.1.count))" : $0.1.replacingOccurrences(of: "\n", with: " ")) }
        return .confirm("\(id.replacingOccurrences(of: "/", with: " · "))\(lines.isEmpty ? "" : "\n" + lines.joined(separator: "\n"))")
    }
    public func run(_ a: JSON, _ x: ToolContext) async throws -> ToolOutput {
        let id = a["id"].string ?? "", args = a["args"].isNull ? JSON.object([:]) : a["args"]
        if let t = await c.tool(id) { try Schema.check(args, t.schema) }
        let r = try await c.call(id: id, args)
        if r.isError { throw SkyError(r.text.clipped(300)) }
        return ToolOutput(r.text.clipped(6000), summary: id.split(separator: "/").last.map(String.init) ?? id, image: Settings.current.pictures ? r.image : nil)
    }
}
