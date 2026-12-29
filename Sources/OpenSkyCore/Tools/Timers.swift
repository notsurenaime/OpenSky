// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

public struct SkyTimer: Sendable, Codable, Identifiable, Equatable {
    public var id: String, label: String, due: Date
}

public actor Timers {
    public private(set) var all: [SkyTimer] = []
    private var tasks: [String: Task<Void, Never>] = [:]
    private var onFire: (@Sendable (SkyTimer) -> Void)?
    private let url: URL?
    public init(url: URL? = Paths.support.appendingPathComponent("timers.json")) { self.url = url }

    /// Restores timers after a restart. Anything missed while the app was closed fires right away.
    public func start(_ onFire: @escaping @Sendable (SkyTimer) -> Void) {
        self.onFire = onFire
        if let url, let d = try? Data(contentsOf: url), let t = try? JSONDecoder().decode([SkyTimer].self, from: d) { all = t.filter { $0.due.timeIntervalSinceNow > -86400 } }
        for t in all { schedule(t) }
    }
    public func add(seconds: Int, label: String) -> SkyTimer {
        let t = SkyTimer(id: String(UUID().uuidString.prefix(6)), label: label, due: Date().addingTimeInterval(Double(seconds)))
        all.append(t); all.sort { $0.due < $1.due }
        save(); schedule(t)
        return t
    }
    public func cancel(_ match: String?) -> [SkyTimer] {
        let k = match?.folded ?? ""
        let gone = k.isEmpty ? all : all.filter { $0.label.folded.contains(k) || $0.id.folded == k }
        for t in gone { tasks.removeValue(forKey: t.id)?.cancel() }
        all.removeAll { gone.contains($0) }
        save()
        return gone
    }
    private func schedule(_ t: SkyTimer) {
        tasks[t.id] = Task { [weak self] in
            // Wall-clock deadline in short steps, so sleep and clock changes do not delay it much.
            while t.due > Date() {
                try? await Task.sleep(for: .seconds(min(15, max(0.02, t.due.timeIntervalSinceNow))))
                if Task.isCancelled { return }
            }
            await self?.fire(t)
        }
    }
    private func fire(_ t: SkyTimer) {
        tasks[t.id] = nil
        all.removeAll { $0.id == t.id }
        save()
        onFire?(t)
    }
    private func save() { if let url, let d = try? JSONEncoder().encode(all) { try? Paths.write(d, to: url) } }
}

public struct TimerTool: Tool {
    let timers: Timers
    public init(_ t: Timers) { timers = t }
    public let name = "timer"
    public let summary = "Countdown timers on this Mac. For a clock time compute seconds from NOW."
    public var parameters: JSON { Schema.object(["action": Schema.choice(["set", "cancel", "list"]), "seconds": Schema.number(), "label": Schema.text(), "more": moreField], ["action"]) }
    public func run(_ a: JSON, _ x: ToolContext) async throws -> ToolOutput {
        switch a["action"].string {
        case "set":
            guard let s = a["seconds"].int, (1...604_800).contains(s) else { throw SkyError("seconds 1…604800 is required", .invalid) }
            let t = await timers.add(seconds: s, label: (a["label"].string ?? "").clipped(80))
            return .done("\(t.label.isEmpty ? "Timer" : t.label) · \(Self.span(s))")
        case "cancel":
            let g = await timers.cancel(a["label"].string)
            return g.isEmpty ? ToolOutput("No such timer.") : .done(g.count == 1 ? L("Timer gestoppt", "Timer cancelled") : L("\(g.count) Timer gestoppt", "\(g.count) timers cancelled"))
        default:
            let t = await timers.all
            return ToolOutput(t.isEmpty ? "No timers." : t.map { "\($0.label.isEmpty ? "Timer" : $0.label): \(Self.span(max(0, Int($0.due.timeIntervalSinceNow)))) left" }.joined(separator: "\n"))
        }
    }
    public static func span(_ s: Int) -> String {
        if s < 60 { return "\(s) s" }
        if s < 3600 { return s % 60 == 0 ? "\(s / 60) min" : "\(s / 60) min \(s % 60) s" }
        return s % 3600 < 60 ? "\(s / 3600) h" : "\(s / 3600) h \(s % 3600 / 60) min"
    }
}
