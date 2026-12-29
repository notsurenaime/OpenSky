// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Synchronization

/// Two local files. `events.jsonl` holds timings and measurements without any content. `dialog.jsonl` holds words and exists only
/// if the conversation log is on or a test runs, which ends by itself.
public enum Trace {
    private static let queue = DispatchQueue(label: "opensky.trace", qos: .utility)
    private static let secret = try! NSRegularExpression(pattern: #"(?i)\b(?:passw[oö]rt\w*|kennwort|password|passphrase|pin|tan|einmalcode|verification code|api[ _-]?(?:key|schlüssel)|access[ _-]?token|bearer|client[ _-]?secret|cvv|kreditkarten\w*)\b|\b(?:sk-|ghp_|github_pat_|xox[baprs]-)[\w-]{8,}|\beyJ[\w-]+\.[\w-]+|\b(?:\d[ -]?){13,19}\b|://[^\s/]+@"#)

    private static let state = Mutex<(run: Int, prefix: String)>((0, ""))
    /// Counts requests, so that everything belonging to one can be found again.
    public static func nextRun() { state.withLock { $0.run += 1 } }
    /// Command line tools write to files of their own. Pretended requests must not mix with real ones.
    public static func separate(_ prefix: String) { state.withLock { $0.prefix = prefix } }
    /// While this is true, words are written down as well.
    public static var testing: Bool { Settings.current.testUntil > Date().timeIntervalSince1970 }

    public static func event(_ name: String, _ fields: [String: JSON] = [:]) { write("events", name, fields, 2_000_000) }
    public static func dialog(_ name: String, _ fields: [String: JSON]) {
        guard Settings.current.journal || testing else { return }
        write("dialog", name, fields.mapValues(clean), 4_000_000)
    }
    static func clean(_ v: JSON) -> JSON {
        switch v {
        case .string(let s): secret.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) == nil ? v : "[hidden]"
        case .array(let a): .array(a.map(clean))
        case .object(let o): .object(o.mapValues(clean))
        default: v
        }
    }
    private static func write(_ file: String, _ name: String, _ fields: [String: JSON], _ limit: Int) {
        let now = Date(), (run, prefix) = state.withLock { $0 }, file = prefix + file
        queue.async {
            var f = fields
            f["event"] = .string(name)
            if run > 0 { f["run"] = .int(run) }
            f["time"] = .string(now.ISO8601Format(.iso8601(timeZone: .current, includingFractionalSeconds: true)))
            let url = Paths.logs.appendingPathComponent(file + ".jsonl"), fm = FileManager.default
            Paths.ensure(Paths.logs)
            if let n = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, n > limit {
                let old = Paths.logs.appendingPathComponent(file + ".1.jsonl")
                try? fm.removeItem(at: old); try? fm.moveItem(at: url, to: old)
            }
            if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
            guard let h = try? FileHandle(forWritingTo: url) else { return }
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: JSON.object(f).data + Data([10]))
        }
    }
    public static func flush() { queue.sync {} }
}

/// Keeps spending visible and bounded.
public actor Meter {
    public struct Month: Codable, Sendable, Equatable { public var month = "", requests = 0, cached = 0; public var usage = Usage() }
    public private(set) var month: Month
    private let url: URL?
    public init(url: URL? = Paths.support.appendingPathComponent("usage.json")) {
        self.url = url
        month = url.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(Month.self, from: $0) } ?? Month()
    }
    static func key() -> String { let c = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: Date()); return "\(c.year!)-\(c.month!)" }
    private func roll() { if month.month != Self.key() { month = Month(month: Self.key()) } }
    public func current() -> Month { roll(); return month }
    public func add(_ u: Usage) { roll(); month.requests += 1; month.usage = month.usage + u; save() }
    public func addCachedPlan() { roll(); month.cached += 1; save() }
    public func check(limit: Double) throws {
        roll()
        if limit > 0, month.usage.cost >= limit {
            throw SkyError(L("Dein Monatslimit von \(limit.formatted(.currency(code: "USD"))) ist erreicht. Du kannst es in den Einstellungen ändern.", "Your monthly limit of \(limit.formatted(.currency(code: "USD"))) is reached. You can change it in Settings."), .declined)
        }
    }
    private func save() { if let url, let d = try? JSONEncoder().encode(month) { try? Paths.write(d, to: url) } }
}
