// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// An error whose text is safe and useful to show to the person using the app.
public struct SkyError: Error, LocalizedError, Sendable, Equatable {
    public enum Kind: Sendable { case message, offline, auth, timeout, declined, ambiguous, invalid }
    public let kind: Kind
    public let text: String
    public init(_ text: String, _ kind: Kind = .message) { self.text = text; self.kind = kind }
    public var errorDescription: String? { text }
}

/// Two languages, no string tables. German is used on German systems, English elsewhere.
public enum Language: String, Sendable, Codable, CaseIterable {
    case german = "de", english = "en"
    public static var system: Language {
        Locale.preferredLanguages.first?.hasPrefix("de") == true ? .german : .english
    }
}
public func L(_ de: String, _ en: String) -> String { Settings.language == .german ? de : en }

public func withTimeout<T: Sendable>(_ seconds: Double, _ what: String, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await work() }
        group.addTask {
            try await Task.sleep(for: .seconds(seconds))
            throw SkyError(L("\(what) antwortet nicht.", "\(what) is not responding."), .timeout)
        }
        defer { group.cancelAll() }
        return try await group.next()!
    }
}

public struct Stopwatch: Sendable {
    private let start = ContinuousClock.now
    public init() {}
    public var ms: Int {
        let c = (ContinuousClock.now - start).components
        return Int(c.seconds * 1000) + Int(c.attoseconds / 1_000_000_000_000_000)
    }
}

extension String {
    /// Case, accents, punctuation and spacing do not matter when comparing names people say aloud.
    public var folded: String {
        let s = replacingOccurrences(of: "ß", with: "ss").replacingOccurrences(of: "₂", with: "2")
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US"))
        return String(s.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }
    /// Lower-cased words separated by single spaces.
    public var words: [String] {
        lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }
    public func clipped(_ n: Int) -> String { count <= n ? self : String(prefix(max(0, n - 1))) + "…" }
}

/// Locations the app owns. Everything is private to the current user.
public enum Paths {
    public static let support: URL = {
        if let p = ProcessInfo.processInfo.environment["OPENSKY_HOME"] { return URL(fileURLWithPath: p) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("OpenSky")
    }()
    public static let logs: URL = {
        if let p = ProcessInfo.processInfo.environment["OPENSKY_HOME"] { return URL(fileURLWithPath: p).appendingPathComponent("Logs") }
        return FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/OpenSky")
    }()
    public static func ensure(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    /// Atomic write with owner-only permissions.
    public static func write(_ data: Data, to url: URL) throws {
        ensure(url.deletingLastPathComponent())
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw SkyError("Could not write \(url.lastPathComponent)")
        }
        if rename(tmp.path, url.path) != 0 {
            try? FileManager.default.removeItem(at: tmp)
            throw SkyError("Could not replace \(url.lastPathComponent)")
        }
    }
}
