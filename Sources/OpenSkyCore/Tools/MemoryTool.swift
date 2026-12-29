// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Facts the person explicitly asked to keep, e.g. "merk dir, dass meine Schreibtischlampe Olaf heißt".
public actor Notes {
    public private(set) var all: [String]
    private let url: URL?
    public init(url: URL? = Paths.support.appendingPathComponent("notes.json")) {
        self.url = url
        all = url.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
    }
    func add(_ s: String) throws {
        guard all.count < 60 else { throw SkyError(L("Mehr als 60 Notizen merke ich mir nicht. Lösch zuerst welche.", "I keep at most 60 notes. Remove some first.")) }
        if !all.contains(s) { all.append(s); save() }
    }
    public func forget(_ value: String) { if let i = all.firstIndex(of:value) { remove(i) } }
    public func remove(_ i: Int) { if all.indices.contains(i) { all.remove(at: i); save() } }
    private func save() { if let url, let d = try? JSONEncoder().encode(all) { try? Paths.write(d, to: url) } }
}
public struct NotesTool: Tool {
    let notes: Notes
    public init(_ n: Notes) { notes = n }
    public let name = "remember"
    public let summary = "Keep or remove a lasting fact or preference, only when the person asks for it. forget takes the number from NOTES."
    public var parameters: JSON { Schema.object(["action": Schema.choice(["keep", "forget"]), "text": ["type": "string", "maxLength": 240], "number": Schema.number()], ["action"]) }
    public func run(_ a: JSON, _ x: ToolContext) async throws -> ToolOutput {
        if a["action"].string == "forget" {
            guard let n = a["number"].int, await notes.all.indices.contains(n - 1) else { throw SkyError("unknown number", .invalid) }
            await notes.remove(n - 1)
            return .done(L("Vergessen", "Forgotten"))
        }
        guard let t = a["text"].string else { throw SkyError("text is required", .invalid) }
        if Trace.clean(.string(t)) != .string(t) { throw SkyError(L("Zugangsdaten merke ich mir nicht.", "I do not keep credentials."), .declined) }
        try await notes.add(t)
        return .done(L("Gemerkt", "Noted"))
    }
}
