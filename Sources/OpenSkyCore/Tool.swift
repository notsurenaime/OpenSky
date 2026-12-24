// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

public struct FrontApp: Sendable, Hashable {
    public var name: String, bundle: String, pid: Int32, window: String
    public init(name: String = "", bundle: String = "", pid: Int32 = 0, window: String = "") { self.name = name; self.bundle = bundle; self.pid = pid; self.window = window }
}

public struct Source: Sendable, Hashable { public var title: String, url: String
    public init(title: String, url: String) { self.title = title; self.url = url } }

public struct ToolOutput: Sendable {
    /// What the model sees.
    public var text: String
    /// A few words for the person, shown next to the check mark.
    public var summary: String
    /// Actions that finish a request need no second model call. That saves most of the latency and cost.
    public var final: Bool
    public var sources: [Source] = []
    public var image: String?
    /// The step ran, but nothing shows that it did anything.
    public var stuck = false
    public init(_ text: String, summary: String = "", final: Bool = false, sources: [Source] = [], image: String? = nil) {
        self.text = text; self.summary = summary; self.final = final; self.sources = sources; self.image = image
    }
    func without(effect: Bool = true) -> ToolOutput { var o = self; o.stuck = effect; return o }
    public static func done(_ summary: String) -> ToolOutput { ToolOutput("ok: " + summary, summary: summary, final: true) }
}

public enum Risk: Sendable, Equatable { case routine, confirm(String) }

/// What a tool may ask of its surroundings while it runs.
public struct ToolContext: Sendable {
    public var app: FrontApp
    public var request: String
    public var confirm: @Sendable (String) async -> Bool
    /// Flies the guide pointer to a screen position (top-left origin). `true` as the last value means a click follows.
    public var point: @Sendable (CGPoint, String, Bool) async -> Void
    /// Changes whenever the person moves the mouse or types.
    public var handsOn: @Sendable () -> Int
    public init(app: FrontApp = FrontApp(), request: String = "", confirm: @escaping @Sendable (String) async -> Bool = { _ in false },
                point: @escaping @Sendable (CGPoint, String, Bool) async -> Void = { _, _, _ in }, handsOn: @escaping @Sendable () -> Int = { 0 }) {
        self.app = app; self.request = request; self.confirm = confirm; self.point = point; self.handsOn = handsOn
    }
}

public protocol Tool: Sendable {
    var name: String { get }
    var summary: String { get }
    var parameters: JSON { get }
    func available() async -> Bool
    func risk(_ args: JSON) async -> Risk
    /// True when the same words always mean the same call, regardless of time, screen or conversation.
    func repeatable(_ args: JSON) -> Bool
    func run(_ args: JSON, _ context: ToolContext) async throws -> ToolOutput
}
extension Tool {
    public func available() async -> Bool { true }
    public func risk(_ args: JSON) async -> Risk { .routine }
    public func repeatable(_ args: JSON) -> Bool { false }
}

/// Compact helpers for writing JSON schemas.
enum Schema {
    static func object(_ p: [String: JSON], _ required: [String] = []) -> JSON {
        ["type": "object", "properties": .object(p), "required": .array(required.map { .string($0) }), "additionalProperties": false]
    }
    static func text(_ d: String = "") -> JSON { d.isEmpty ? ["type": "string"] : ["type": "string", "description": .string(d)] }
    static func number(_ d: String = "") -> JSON { d.isEmpty ? ["type": "integer"] : ["type": "integer", "description": .string(d)] }
    static func choice(_ v: [String], _ d: String = "") -> JSON {
        let e: JSON = .array(v.map { .string($0) })
        return d.isEmpty ? ["type": "string", "enum": e] : ["type": "string", "enum": e, "description": .string(d)]
    }
    static func list(_ d: String) -> JSON { ["type": "array", "items": ["type": "string"], "description": .string(d)] }

    /// Validates the subset of JSON schema that tools here use. Model output is never trusted.
    static func check(_ v: JSON, _ s: JSON, _ path: String = "") throws {
        func bad(_ why: String) -> SkyError { SkyError("Invalid argument \(path.isEmpty ? "object" : path): \(why)", .invalid) }
        if let e = s["enum"].array, !e.contains(v) { throw bad("must be one of " + e.map(\.text).joined(separator: ", ").clipped(300)) }
        let types: [String] = s["type"].string.map { [$0] } ?? s["type"].array?.compactMap(\.string) ?? []
        if !types.isEmpty {
            let ok = types.contains { t in
                switch t {
                case "object": v.object != nil
                case "array": v.array != nil
                case "string": v.string != nil
                case "integer": v.int != nil
                case "number": v.double != nil
                case "boolean": v.bool != nil
                case "null": v.isNull
                default: true
                }
            }
            if !ok { throw bad("expected " + types.joined(separator: "/")) }
        }
        if let o = v.object, let p = s["properties"].object {
            for r in (s["required"].array ?? []).compactMap(\.string) where o[r] == nil { throw bad("missing \(r)") }
            for (k, x) in o {
                if let sub = p[k] { try check(x, sub, path.isEmpty ? k : path + "." + k) }
                else if s["additionalProperties"].bool == false { throw bad("unknown \(k)") }
            }
        }
        if let a = v.array { for x in a { try check(x, s["items"], path + "[]") } }
        if let t = v.string, let m = s["maxLength"].int, t.count > m { throw bad("too long") }
        if let d = v.double { if let lo = s["minimum"].double, d < lo { throw bad("too small") }; if let hi = s["maximum"].double, d > hi { throw bad("too large") } }
    }
    /// Models often write null for "not set". Dropping it is safer than guessing a value.
    static func tidy(_ v: JSON) -> JSON {
        guard let o = v.object else { return v }
        return .object(o.filter { !$0.value.isNull && $0.value != .string("") })
    }
}

/// Lets a tool say that more steps follow, so the agent keeps going instead of finishing early.
let moreField: JSON = ["type": "boolean", "description": "true only if you still need another step after this result"]
