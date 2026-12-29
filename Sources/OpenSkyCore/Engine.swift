// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Wires everything together. The app and the command line use the same engine.
public final class Engine: Sendable {
    public let connections: Connections
    public let home = HomeAssistant()
    public let timers = Timers()
    public let workspace = WorkspaceIndex()
    public let jobs: JobQueue
    public let notes = Notes()
    public let meter = Meter()
    public let plans = PlanCache()
    public let apps = AppIndex()
    public let search = WebSearch()
    public let screen: ScreenTool
    public let assistant: Assistant
    public let model: ChatClient
    private let key = KeyBox()
    private let players: Players

    actor Players {
        let c: Connections
        private(set) var line = ""
        private var stamp = Date.distantPast
        init(_ c: Connections) { self.c = c }
        /// What is playing, refreshed in the background so a request never waits for it.
        func refresh(maxAge: Double = 2) async {
            guard Date().timeIntervalSince(stamp) > maxAge else { return }
            stamp = Date()
            async let m = state("music", "status", [:], MusicTool.describe)
            async let v = state("video", "popout", ["action": "status"], VideoTool.describe)
            line = [await m.map { "MUSIC " + $0 }, await v.map { "VIDEO " + $0 }].compactMap { $0 }.joined(separator: " · ")
        }
        private func state(_ role: String, _ tool: String, _ args: JSON, _ say: (JSON) -> String) async -> String? {
            guard await c.hasRole(role), let r = try? await c.call(role: role, tool, args, timeout: 2, read: true), !r.isError else { return nil }
            let s = say(r.json)
            // Positions change constantly and are not needed here.
            return String(s.split(separator: ", position").first ?? "")
        }
    }
    final class KeyBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: String?
        func get() -> String? { lock.lock(); defer { lock.unlock() }; if value == nil { value = Secrets.modelKey() }; return value }
        func forget() { lock.lock(); value = nil; lock.unlock() }
    }

    public init(model override: (any ChatModel)? = nil, extra: [any Tool] = [], desktop: any Desktop = MacDesktop()) {
        let c = Connections(), h = home, n = notes, key = self.key
        connections = c
        screen = ScreenTool(desktop)
        let p = Players(c)
        players = p
        model = ChatClient(key: { key.get() })
        jobs = JobQueue(model:override ?? model,tools:[search,ReadPage(search)],meter:meter,location:Settings.current.saveJobs ? JobQueue.path : nil)
        let tools: [any Tool] = [HomeTool(h), MusicTool(c), VideoTool(c), MacTool(apps), SystemTool(), screen, PictureTool(), search, ReadPage(search),
                                 TimerTool(timers), CalendarTool(), NotesTool(n), WorkspaceTool(index:workspace), JobsTool(queue:jobs), LifeTool(), FindTools(c), UseTool(c)] + extra
        assistant = Assistant(model: override ?? model, tools: tools, plans: plans, meter: meter) {
            var stable: [String] = [], live: [String] = []
            let s = Settings.current
            if !s.instructions.isEmpty { stable.append("PREFERENCES\n" + s.instructions.clipped(2000)) }
            let notes = await n.all
            if !notes.isEmpty { stable.append("NOTES\n" + notes.enumerated().map { "\($0 + 1). \($1)" }.joined(separator: "\n")) }
            let inventory = await h.inventory()
            if !inventory.isEmpty { stable.append("HOME\n" + inventory) }
            let o = await c.overview()
            if !o.isEmpty { stable.append("CONNECTIONS\n" + o) }
            let lights = await h.lightsLine()
            if !lights.isEmpty { live.append("LIGHTS " + lights) }
            let playing = await p.line
            if !playing.isEmpty { live.append(playing) }
            return Assistant.Surroundings(stable: stable.joined(separator: "\n\n"), live: live.joined(separator: " · "))
        }
    }

    public func start() async {
        let s = Settings.current
        Task(priority:.utility) { await workspace.refresh(); await workspace.warmFiles() }
        await connections.configure(s.servers)
        if !s.homeAssistantURL.isEmpty { await home.start(s.homeAssistantURL) }
        Task { await prime() }
    }
    /// Called when a conversation is about to start: opens connections and refreshes live state.
    public func prime() async {
        async let a: Void = model.warm()
        async let b: Void = players.refresh()
        async let c: Void = search.warm()
        _ = await (a, b, c)
    }
    public func keyChanged() { key.forget() }
    public var hasKey: Bool { key.get() != nil }
    public func stop() async { await jobs.stop(); await connections.shutdown(); await home.stop(); Trace.flush() }
}
