// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import Foundation

/// What `ScreenTool` needs from the desktop. Tests replace it with a scripted window.
public protocol Desktop: Sendable {
    func front() async -> FrontApp
    func snapshot(_ app: FrontApp) async throws -> UISnapshot
    /// The window that has the focus, as in `UISnapshot.place`. Quick enough to ask right before every step.
    func window(_ app: FrontApp) async -> Int
    func perform(_ step: ScreenTool.Step, on node: UINode?) async -> Bool
}

public struct MacDesktop: Desktop {
    let reader = ScreenReader()
    public init() {}
    public func front() async -> FrontApp {
        guard let a = NSWorkspace.shared.frontmostApplication else { return FrontApp() }
        return FrontApp(name: a.localizedName ?? "", bundle: a.bundleIdentifier ?? "", pid: a.processIdentifier)
    }
    public func snapshot(_ app: FrontApp) async throws -> UISnapshot { try await reader.snapshot(pid: app.pid, app: app.name) }
    public func window(_ app: FrontApp) async -> Int { await reader.window(pid: app.pid) }
    public func perform(_ step: ScreenTool.Step, on node: UINode?) async -> Bool {
        let app = await front()
        func click(_ n: UINode) async -> Bool { await reader.reaches(n.center, pid: app.pid) && Input.click(n.center) }
        switch step {
        case .press:
            guard let node else { return false }
            if node.actions.contains("press"), await reader.press(node.id) { return true }
            return await click(node)
        case .write(_, let text, let submit):
            guard let node else { return false }
            if !submit, await reader.setValue(node.id, text) { return true }
            _ = await reader.focus(node.id)
            try? await Task.sleep(for: .milliseconds(50))
            if await !reader.takesInput(node.id, pid: app.pid) {
                guard await click(node) else { return false }
                try? await Task.sleep(for: .milliseconds(80))
                // Typing anywhere else could overwrite something.
                guard await reader.takesInput(node.id, pid: app.pid) else { return false }
            }
            guard await Input.key("cmd+a") else { return false }
            Input.type(text)
            if submit { try? await Task.sleep(for: .milliseconds(40)); return await Input.key("enter") }
            return true
        case .key(let k): return await Input.key(k)
        case .scroll(_, let n):
            guard let node, await reader.reaches(node.center, pid: app.pid) else { return false }
            return Input.scroll(node.center, Int32(n))
        }
    }
}

public struct ScreenTool: Tool {
    public enum Step: Sendable, Equatable {
        case press(Int), write(Int, String, Bool), key(String), scroll(Int, Int)
        var target: Int? { switch self { case .press(let i), .write(let i, _, _), .scroll(let i, _): i; case .key: nil } }
    }
    let desktop: any Desktop
    let memory = Memory()
    actor Memory { var last: (FrontApp, UISnapshot)?; func keep(_ a: FrontApp, _ s: UISnapshot) { last = (a, s) } }
    public init(_ d: any Desktop = MacDesktop()) { desktop = d }

    public let name = "screen"
    public let summary = "See and operate the frontmost app. look first, then act with the ids it returned. act returns the new window state. Batch steps only while they stay in one view, e.g. fill several fields. write replaces a field's text; submit presses Return. For questions like \"where is …\" or \"wo kann ich …\" look, then show the control: it moves the pointer there without using it. That is the answer, no text needed. Set last when these steps complete the request."
    public var parameters: JSON {
        Schema.object([
            "action": Schema.choice(["look", "act", "show"]),
            "steps": ["type": "array", "maxItems": 8, "items": Schema.object([
                "do": Schema.choice(["press", "write", "key", "scroll"]), "id": Schema.number(), "text": ["type": "string", "maxLength": 4000],
                "submit": ["type": "boolean"], "key": Schema.text("e.g. escape, cmd+f"), "lines": Schema.number("negative scrolls down"),
            ], ["do"])],
            "id": Schema.number("show"), "last": ["type": "boolean"],
        ], ["action"])
    }

    static func steps(_ a: JSON) throws -> [Step] {
        try (a["steps"].array ?? []).map { s in
            func id() throws -> Int { guard let i = s["id"].int else { throw SkyError("id is required", .invalid) }; return i }
            switch s["do"].string {
            case "press": return .press(try id())
            case "write":
                guard let t = s["text"].string else { throw SkyError("text is required", .invalid) }
                return .write(try id(), t, s["submit"].bool ?? false)
            case "key":
                guard let k = Input.normalize(s["key"].string ?? "") else { throw SkyError("unsupported key", .invalid) }
                return .key(k)
            case "scroll": return .scroll(try id(), max(-40, min(40, s["lines"].int ?? -8)))
            default: throw SkyError("unknown step", .invalid)
            }
        }
    }

    public func run(_ a: JSON, _ x: ToolContext) async throws -> ToolOutput {
        let app = await desktop.front()
        if a["action"].string == "look" {
            var s = try await desktop.snapshot(app)
            // Browsers need a moment after the first request before their tree is complete.
            if s.nodes.count < 4 { try await Task.sleep(for: .milliseconds(350)); s = try await desktop.snapshot(app) }
            await memory.keep(app, s)
            return ToolOutput(s.render())
        }
        guard let (seen, old) = await memory.last, seen.pid == app.pid else { throw SkyError("Use look first, the front app changed.", .invalid) }
        if a["action"].string == "show" {
            guard let i = a["id"].int, let n = old.node(i) else { throw SkyError("unknown id", .invalid) }
            let now = try await desktop.snapshot(app)
            guard let n = now.same(as: n) else { throw SkyError("That control moved. Use look again.", .invalid) }
            await memory.keep(app, now)
            await x.point(n.center, n.label, false)
            return .done(n.label.isEmpty ? L("Hier", "Here") : n.label.clipped(60))
        }
        let steps = try Self.steps(a)
        guard !steps.isEmpty else { throw SkyError("steps are required", .invalid) }
        let targets = try steps.compactMap { s -> UINode? in
            guard let i = s.target else { return nil }
            guard let n = old.node(i) else { throw SkyError("Unknown id \(i). Use look again.", .invalid) }
            if n.secure { throw SkyError(L("Passwortfelder füllst du bitte selbst aus.", "Please fill in password fields yourself."), .declined) }
            if case .scroll = s { return nil }
            return n
        }
        let keys = steps.compactMap { if case .key(let k) = $0 { k } else { nil } }
        // Decide on what has the focus now, not on what had it when the planner looked.
        let present = keys.contains("enter") || keys.contains("space") ? try await desktop.snapshot(app) : old
        var known = old
        for i in known.nodes.indices { known.nodes[i].focused = present.nodes.contains { $0.focused && $0.role == known.nodes[i].role && $0.label == known.nodes[i].label && $0.page == known.nodes[i].page } }
        let reason = Guard.reason(app: app.name, targets: targets, keys: keys) ?? Guard.keyboard(steps, in: known)
        if let reason {
            let detail = steps.map { s -> String in
                let n = s.target.flatMap(old.node)?.label.clipped(50) ?? ""
                switch s { case .press: return "→ \(n)"; case .write(_, let t, let e): return "\(n.isEmpty ? "" : n + ": ")„\(t.clipped(120))“\(e ? " ↩" : "")"; case .key(let k): return k; case .scroll: return "" }
            }.filter { !$0.isEmpty }.joined(separator: "\n")
            guard await x.confirm("\(app.name) · \(reason)\n\(detail)") else { throw SkyError(L("Abgebrochen.", "Cancelled."), .declined) }
        }

        var current = old, before = old, restless: Set<String> = [], acted: [(Step, UINode?)] = []
        for (i, step) in steps.enumerated() {
            try Task.checkCancellation()
            let hands = x.handsOn()
            guard await desktop.front().pid == app.pid else { throw SkyError(L("Die aktive App hat gewechselt.", "The active app changed."), .declined) }
            // Look again right before acting. Nothing is clicked from a stale position.
            if step.target != nil || i == steps.count - 1 { current = try await desktop.snapshot(app) }
            if i == 0 { restless = Effect.restless(old, current) }
            guard same(await desktop.window(app), old.place) else {
                current = try await desktop.snapshot(app)
                await memory.keep(app, current)
                return ToolOutput("Step \(i + 1) not done, another window of \(app.name) is in front now. Go on only if it is the one the request is about.\n" + current.render())
            }
            var node: UINode?
            if let id = step.target, let planned = old.node(id) {
                guard let n = current.same(as: planned) else { await memory.keep(app, current); return ToolOutput("Step \(i + 1) not done, the control changed. Current state:\n" + current.render()) }
                guard n.enabled || { if case .scroll = step { true } else { false } }() else { return ToolOutput("Step \(i + 1) not done, \"\(n.label)\" is disabled.\n" + current.render()) }
                if n.secure { throw SkyError(L("Passwortfelder füllst du bitte selbst aus.", "Please fill in password fields yourself."), .declined) }
                node = n
                if case .scroll = step {} else { await x.point(n.center, n.label, true) }
            } else if current.nodes.contains(where: { $0.focused && $0.secure }) { throw SkyError(L("Passwortfelder füllst du bitte selbst aus.", "Please fill in password fields yourself."), .declined) }
            guard hands == x.handsOn(), await desktop.front().pid == app.pid, same(await desktop.window(app), old.place) else { throw SkyError(L("Du hast übernommen. Ich habe angehalten.", "You took over, so I stopped."), .declined) }
            before = current
            guard await desktop.perform(step, on: node) else { throw SkyError(L("Das Element reagiert nicht oder ist verdeckt.", "The control does not respond or is covered.")) }
            acted.append((step, node))
        }
        // Wait for the interface to react instead of sleeping a fixed time.
        guard let (step, node) = acted.last else { throw SkyError("steps are required", .invalid) }
        var after = before, last = 0, effect = Effect.missing("")
        for i in 0..<12 {
            try await Task.sleep(for: .milliseconds(i < 4 ? 60 : 130))
            let now = await desktop.front()
            if now.pid != app.pid { after = try await desktop.snapshot(now); await memory.keep(now, after); return ToolOutput("The front app is now \(now.name).\n" + after.render()) }
            after = try await desktop.snapshot(app)
            effect = Effect.judge(step, node, before: before, after: after, restless: restless)
            let s = after.signature
            if effect == .confirmed, a["last"].bool == true || s == last { break }
            if effect == .changed, s == last { break }
            last = s
        }
        // Earlier fields of the same batch have to hold their text as well.
        if effect.counts, after.place == before.place {
            for (s, n) in acted.dropLast() {
                guard case .write(_, _, false) = s, let n, after.same(as: n) != nil else { continue }
                let e = Effect.judge(s, n, before: before, after: after)
                if !e.counts { effect = e }
            }
        }
        await memory.keep(app, after)
        let label = targets.last?.label.clipped(60) ?? ""
        let name = label.isEmpty ? L("Erledigt", "Done") : label
        if case .missing(let why) = effect {
            return ToolOutput("Sent, but not confirmed: \(why). Do not claim success and do not blindly repeat it. State:\n" + after.render(), summary: name)
        }
        if a["last"].bool == true { return .done(name) }
        return ToolOutput("Done. New state:\n" + after.render(), summary: name)
    }
    /// 0 means that the window is not known.
    private func same(_ a: Int, _ b: Int) -> Bool { a == 0 || b == 0 || a == b }
}
