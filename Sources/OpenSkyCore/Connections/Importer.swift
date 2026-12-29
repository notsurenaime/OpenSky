// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Finds MCP servers that other apps on this Mac already use. Reading happens only when the person asks for it.
public enum Importer {
    public struct Found: Sendable, Identifiable, Equatable {
        public var id: String { config.id }
        public var config: ServerConfig, origin: String
        /// Kept in memory until the import is confirmed, then moved to the keychain. Never logged.
        var headers: [String: String] = [:], secretEnv: [String: String] = [:], sealed = false
        public var needsKeychain: Bool { !headers.isEmpty || !secretEnv.isEmpty || sealed }
    }
    static let roles = ["notchmusic": "music", "popout": "video"]
    /// Home Assistant has its own direct connection. The others only make sense inside their host app.
    static let skip: Set<String> = ["home-assistant", "homeassistant", "node_repl"]

    public static func scan(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [Found] {
        var all: [Found] = []
        func add(_ f: [Found]) { for x in f where !skip.contains(x.id) && !all.contains(where: { $0.id == x.id }) { all.append(x) } }
        if let t = try? String(contentsOf: home.appendingPathComponent(".codex/config.toml"), encoding: .utf8) { add(codex(t)) }
        for (p, n) in [(".claude.json", "Claude Code"), ("Library/Application Support/Claude/claude_desktop_config.json", "Claude"), (".cursor/mcp.json", "Cursor")] {
            if let d = try? Data(contentsOf: home.appendingPathComponent(p)), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let s = j["mcpServers"] as? [String: Any] {
                add(s.sorted { $0.key < $1.key }.compactMap { make($0.key, $0.value as? [String: Any] ?? [:], n) })
            }
        }
        return all
    }
    /// Stores secrets in the keychain and returns the settings entry.
    public static func adopt(_ f: Found) throws -> ServerConfig {
        var c = f.config
        func keep(_ v: [String: String], _ kind: String) throws -> String? {
            guard !v.isEmpty else { return nil }
            let name = "mcp-\(c.id)-\(kind)"
            try Secrets.write(String(decoding: try JSONEncoder().encode(v), as: UTF8.self), name)
            return name
        }
        c.headersSecret = try keep(f.headers, "headers"); c.envSecret = try keep(f.secretEnv, "env")
        if f.sealed {
            var j: [String: JSON] = [:]
            if let a = c.args { j["args"] = .array(a.map { .string($0) }) }
            if let u = c.url { j["url"] = .string(u) }
            let name = "mcp-\(c.id)-launch"
            try Secrets.write(JSON.object(j).text, name)
            c.launchSecret = name; c.args = nil; c.url = nil
        }
        return c
    }
    /// Better one harmless value too many in the keychain than one password in a file.
    static func looksSecret(_ s: String) -> Bool {
        s.range(of: #"(?i)bearer |token|secret|passw|api[-_]?key|auth|credential|://[^/@\s]*:[^/@\s]*@|\b(sk|pk|ghp|gho|xox[a-z]|glpat|pat)[-_][A-Za-z0-9]|(^|[=:/ ])(?=[A-Za-z0-9_-]*\d)[A-Za-z0-9_-]{24,}($|[/&?])"#, options: .regularExpression) != nil
    }

    static func make(_ id: String, _ v: [String: Any], _ origin: String) -> Found? {
        if v["enabled"] as? Bool == false { return nil }
        let clean = String(id.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "-" })
        var c = ServerConfig(id: clean, title: id, role: roles[id.lowercased()])
        var f = Found(config: c, origin: origin)
        if let u = v["url"] as? String {
            guard let p = URL(string: u), ["https", "http"].contains(p.scheme) else { return nil }
            c.url = u
            f.headers = (v["http_headers"] ?? v["headers"]) as? [String: String] ?? [:]
        } else if let cmd = v["command"] as? String, !cmd.isEmpty {
            c.command = cmd; c.args = v["args"] as? [String]
            // Names do not tell reliably which variables are secret, so all of them go to the keychain.
            f.secretEnv = v["env"] as? [String: String] ?? [:]
        } else { return nil }
        f.config = c
        f.sealed = (c.args ?? []).contains(where: looksSecret) || c.url.map(looksSecret) == true
        return f
    }

    static func codex(_ text: String) -> [Found] {
        var servers: [String: [String: Any]] = [:], order: [String] = []
        var path: [String] = []
        var lines = text.components(separatedBy: "\n")[...]
        while let raw = lines.popFirst() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                var s = Scanner(line); s.i += line.hasPrefix("[[") ? 2 : 1
                path = s.keyPath()
                if path.first == "mcp_servers", path.count == 2, servers[path[1]] == nil { servers[path[1]] = [:]; order.append(path[1]) }
                continue
            }
            guard path.first == "mcp_servers", path.count >= 2, !line.isEmpty, !line.hasPrefix("#") else { continue }
            var body = line
            // Arrays may span lines.
            while Scanner(body).openBrackets > 0, let next = lines.popFirst() { body += "\n" + next }
            var s = Scanner(body)
            let key = s.keyPath(); s.skip(); guard s.take("=") else { continue }
            guard let v = s.value() else { continue }
            var target = servers[path[1]] ?? [:]
            let full = Array(path.dropFirst(2)) + key
            if full.count == 1 { target[full[0]] = v }
            else if full.count == 2 { var t = target[full[0]] as? [String: Any] ?? [:]; t[full[1]] = v; target[full[0]] = t.compactMapValues { $0 as? String }.count == t.count ? t.compactMapValues { $0 as? String } : t }
            servers[path[1]] = target
        }
        return order.compactMap { make($0, servers[$0] ?? [:], "Codex") }
    }
    /// Just enough TOML for server entries.
    struct Scanner {
        let c: [Character]; var i = 0
        init(_ s: String) { c = Array(s) }
        var peek: Character? { i < c.count ? c[i] : nil }
        mutating func skip() {
            while let p = peek { if p.isWhitespace { i += 1 } else if p == "#" { while let q = peek, q != "\n" { _ = q; i += 1 } } else { return } }
        }
        mutating func take(_ x: Character) -> Bool { skip(); if peek == x { i += 1; return true }; return false }
        var openBrackets: Int {
            var s = self, n = 0
            while let p = s.peek {
                if p == "\"" || p == "'" { _ = s.string(); continue }
                if p == "#" { while let q = s.peek, q != "\n" { _ = q; s.i += 1 }; continue }
                if p == "[" || p == "{" { n += 1 } else if p == "]" || p == "}" { n -= 1 }
                s.i += 1
            }
            return n
        }
        mutating func string() -> String {
            guard let q = peek else { return "" }
            i += 1; var o = ""
            while let p = peek {
                i += 1
                if p == q { break }
                if p == "\\", q == "\"", let n = peek {
                    i += 1
                    switch n { case "n": o += "\n"; case "t": o += "\t"; case "r": o += "\r"
                    case "u", "U": let k = n == "u" ? 4 : 8; let h = String(c[i..<min(c.count, i + k)]); i = min(c.count, i + k); if let v = UInt32(h, radix: 16), let u = Unicode.Scalar(v) { o.unicodeScalars.append(u) }
                    default: o.append(n) }
                } else { o.append(p) }
            }
            return o
        }
        mutating func keyPath() -> [String] {
            var out: [String] = []
            while true {
                skip(); guard let p = peek else { return out }
                if p == "\"" || p == "'" { out.append(string()) }
                else { var k = ""; while let q = peek, q.isLetter || q.isNumber || q == "_" || q == "-" { k.append(q); i += 1 }; if k.isEmpty { return out }; out.append(k) }
                skip(); if peek == "." { i += 1 } else { return out }
            }
        }
        mutating func value() -> Any? {
            skip(); guard let p = peek else { return nil }
            if p == "\"" || p == "'" { return string() }
            if p == "[" { i += 1; var a: [Any] = []
                while true { skip(); if take("]") { break }; guard let v = value() else { return nil }; a.append(v); _ = take(",") }
                return a.compactMap { $0 as? String }.count == a.count ? a.compactMap { $0 as? String } : a }
            if p == "{" { i += 1; var d: [String: Any] = [:]
                while true { skip(); if take("}") { break }; let k = keyPath(); guard !k.isEmpty, take("="), let v = value() else { return nil }; d[k.joined(separator: ".")] = v; _ = take(",") }
                let s = d.compactMapValues { $0 as? String }; return s.count == d.count ? s : d }
            var w = ""; while let q = peek, !q.isWhitespace, ![",", "]", "}", "#"].contains(q) { w.append(q); i += 1 }
            if w == "true" || w == "false" { return w == "true" }
            if let n = Double(w) { return n }
            return w
        }
    }
}
