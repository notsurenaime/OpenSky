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
    /// Every command of the menu bar.
    func menus(_ app: FrontApp) async throws -> [MenuCommand]
    /// Text read from the picture of the window. Empty where that is not possible or not allowed.
    func sight(_ app: FrontApp) async -> [UINode]
    /// Whether `sight` is allowed.
    func sees() async -> Bool
    /// The window itself as a data: URL.
    func picture(_ app: FrontApp) async -> String?
}
public extension Desktop {
    func menus(_ app: FrontApp) async throws -> [MenuCommand] { [] }
    func sight(_ app: FrontApp) async -> [UINode] { [] }
    func sees() async -> Bool { true }
    func picture(_ app: FrontApp) async -> String? { nil }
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
    public func menus(_ app: FrontApp) async throws -> [MenuCommand] { try await reader.menus(pid: app.pid) }
    public func sees() async -> Bool { Sight.allowed }
    public func sight(_ app: FrontApp) async -> [UINode] { await Sight.read(pid: app.pid) }
    public func picture(_ app: FrontApp) async -> String? {
        guard Settings.current.pictures, !PictureTool.keepsSecrets(app.name) else { return nil }
        return await Sight.window(pid: app.pid, limit: CGFloat(Picture.limit)).flatMap { Picture.link($0.0) }
    }
    public func perform(_ step: ScreenTool.Step, on node: UINode?) async -> Bool {
        let app = await front()
        guard app.pid > 0, !Task.isCancelled else { return false }
        func click(_ n: UINode) async -> Bool { await reader.reaches(n.center, pid: app.pid) && Input.click(n.center) }
        switch step {
        case .press:
            guard let node else { return false }
            if node.actions.contains("press"), await reader.press(node.id) { return true }
            return await click(node)
        case .double:
            guard let node else { return false }
            if await reader.open(node.id) { return true }
            return await reader.reaches(node.center, pid: app.pid) && Input.click(node.center, times: 2)
        case .context:
            guard let node else { return false }
            if await reader.contextMenu(node.id) { return true }
            return await reader.reaches(node.center, pid: app.pid) && Input.click(node.center, right: true)
        case .menu(let path): return await reader.choose(path)
        case .wait: return true
        case .write(_, let text, let submit):
            guard let node, !node.secure, node.isField || node.role == "slider" else { return false }
            if node.role == "slider" { return await Double(text.replacingOccurrences(of: ",", with: ".")).asyncMap { await reader.slide(node.id, $0) } ?? false }
            if !submit, await reader.setValue(node.id, text) { return true }
            _ = await reader.focus(node.id)
            func focused() async -> Bool {
                guard !Task.isCancelled, await front().pid == app.pid else { return false }
                return await reader.takesInput(node.id, pid: app.pid)
            }
            if !(await focused()) { try? await Task.sleep(for: .milliseconds(35)) }
            if !(await focused()) {
                guard !Task.isCancelled, await front().pid == app.pid else { return false }
                guard await click(node) else { return false }
                try? await Task.sleep(for: .milliseconds(80))
                // Typing anywhere else could overwrite something.
                guard await focused() else { return false }
            }
            guard await Input.key("cmd+a"), await focused() else { return false }
            Input.type(text)
            if submit {
                try? await Task.sleep(for: .milliseconds(40))
                guard await focused(), await reader.holds(node.id, text) else { return false }
                return await Input.key("enter")
            }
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
        case press(Int), double(Int), context(Int), write(Int, String, Bool), key(String), scroll(Int, Int), menu([String]), wait(String, Int)
        var kind: String { switch self { case .press: "press"; case .double: "double"; case .context: "context"; case .write: "write"; case .key: "key"; case .scroll: "scroll"; case .menu: "menu"; case .wait: "wait" } }
        var target: Int? { switch self { case .press(let i), .double(let i), .context(let i), .write(let i, _, _), .scroll(let i, _): i; case .key, .menu, .wait: nil } }
    }
    let desktop: any Desktop
    let memory = Memory()
    actor Memory {
        var last: (FrontApp, UISnapshot)?, hands = 0
        func keep(_ a: FrontApp, _ s: UISnapshot, _ h: Int? = nil) { last = (a, s); if let h { hands = h } }
    }
    public init(_ d: any Desktop = MacDesktop()) { desktop = d }

    public let name = "screen"
    public let summary = "See and operate the frontmost app. look first, then act with the ids it returned. act returns the new window state. Batch steps only while they stay in one view, e.g. fill several fields. write replaces a field's text; submit presses Return. For questions like \"where is …\" or \"wo kann ich …\" look, then show the control: it moves the pointer there without using it. That is the answer, no text needed. Further steps: menu runs a command of the menu bar by its path (\"File > New\"), often the surest way; action menus lists them all. double opens a file or list entry, context opens the right-click menu, scroll without id moves the main area, wait pauses until a text appears or some seconds pass. visual=true on look also shows you the picture of the window and reads its text, for apps whose controls are missing. Set last only when these steps complete the whole request."
    public var parameters: JSON {
        Schema.object([
            "action": Schema.choice(["look", "act", "show", "menus"]),
            "steps": ["type": "array", "maxItems": 8, "items": Schema.object([
                "do": Schema.choice(["press", "write", "key", "scroll", "menu", "double", "context", "wait"]), "id": Schema.number(), "text": ["type": "string", "maxLength": 4000, "description": "write: the text or slider number, menu: the path, wait: the text to wait for"],
                "submit": ["type": "boolean"], "key": Schema.text("e.g. escape, cmd+f"), "lines": Schema.number("negative scrolls down"), "seconds": Schema.number("wait, at most 15"),
            ], ["do"])],
            "id": Schema.number("show"), "visual": ["type": "boolean"], "last": ["type": "boolean"],
        ], ["action"])
    }

    static func steps(_ a: JSON) throws -> [Step] {
        let items = a["steps"].array ?? []
        guard items.count <= 8 else { throw SkyError("Use at most 8 steps in one view.", .invalid) }
        return try items.map { s in
            func id() throws -> Int { guard let i = s["id"].int else { throw SkyError("id is required", .invalid) }; return i }
            switch s["do"].string {
            case "press": return .press(try id())
            case "double": return .double(try id())
            case "context": return .context(try id())
            case "wait": return .wait(s["text"].string ?? "", max(1, min(15, s["seconds"].int ?? (s["text"].string == nil ? 2 : 10))))
            case "menu":
                guard let t = s["text"].string else { throw SkyError("text with the menu path is required", .invalid) }
                return .menu([t])
            case "write":
                guard let t = s["text"].string else { throw SkyError("text is required", .invalid) }
                return .write(try id(), t, s["submit"].bool ?? false)
            case "key":
                guard let k = Input.normalize(s["key"].string ?? "") else { throw SkyError("unsupported key", .invalid) }
                return .key(k)
            case "scroll": return .scroll(s["id"].int ?? -1, max(-40, min(40, s["lines"].int ?? -8)))
            default: throw SkyError("unknown step", .invalid)
            }
        }
    }

    /// Reads the window. Right after a start or a click it may still be on its way.
    private func view(_ app: FrontApp, visual: Bool = false) async throws -> UISnapshot {
        var s: UISnapshot?
        for delay in [0, 60, 140, 250, 400] {
            try Task.checkCancellation()
            if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
            do { s = try await desktop.snapshot(app) }
            catch let e as SkyError where e.kind == .message { s = nil; continue }
            // Small native dialogs may already be complete.
            if let state = s, state.nodes.count >= 4 || state.nodes.contains(where: { $0.isField }) || delay >= 140 { break }
        }
        guard var s else { throw SkyError("No window") }
        // Window buttons alone mean that the app does not describe what it shows.
        let sparse = s.nodes.count(where: \.interactive) <= 3 && !s.nodes.contains(where: { $0.isField })
        if visual || sparse, !s.nodes.contains(where: { $0.secure }), !PictureTool.keepsSecrets(app.name) {
            s.nodes += await desktop.sight(app).filter { n in !s.nodes.contains { $0.label == n.label && abs($0.center.x - n.center.x) < 30 && abs($0.center.y - n.center.y) < 14 } }
        }
        try Task.checkCancellation()
        return s
    }
    private static func handover() -> SkyError { Trace.event("took_over"); return SkyError(L("Du hast übernommen. Ich habe angehalten.", "You took over, so I stopped."), .declined) }
    /// The person clicked or typed since OpenSky last looked.
    private func tookOver(_ x: ToolContext) async -> Bool { await memory.hands != x.handsOn() }

    public func run(_ a: JSON, _ x: ToolContext) async throws -> ToolOutput {
        try Task.checkCancellation()
        let app = await desktop.front()
        let visual = a["visual"].bool == true
        if a["action"].string == "look" {
            let s: UISnapshot
            do { s = try await view(app, visual: visual) }
            catch let e as SkyError where e.kind == .message { return ToolOutput("\(app.name) is in front but has no open window. Use the menu step (File > New, Window > …) or mac open_app.") }
            await memory.keep(app, s, x.handsOn())
            // Without this hint the planner presses keys blindly.
            let sees = await desktop.sees(), blind = !sees && s.nodes.count(where: \.interactive) < 6
            return ToolOutput(s.render() + (blind ? "\n(This app does not describe its controls, and OpenSky may not read the picture of the window. Use only the menu step or shortcuts you are sure of. Otherwise stop and say that screen recording for OpenSky has to be allowed in the settings of OpenSky under Start.)" : ""), image: visual && !s.nodes.contains(where: { $0.secure }) ? await desktop.picture(app) : nil)
        }
        if a["action"].string == "menus" {
            return ToolOutput(MenuCommand.render(try await desktop.menus(app), app.name))
        }
        guard ["act", "show"].contains(a["action"].string ?? "") else { throw SkyError("Unknown screen action", .invalid) }
        let planned = try Self.steps(a)
        // Menu commands and shortcuts need no look first, so an app without a window can be used as well.
        var kept = await memory.last
        if kept?.0.pid != app.pid, a["action"].string == "act", planned.allSatisfy({ $0.target == nil }) {
            kept = (app, (try? await desktop.snapshot(app)) ?? UISnapshot(app: app.name, nodes: []))
            await memory.keep(app, kept!.1, x.handsOn())
        }
        guard let (seen, old) = kept, seen.pid == app.pid else { throw SkyError("The front app is \(app.name). Use look first, or mac open_app to bring the right one back.", .invalid) }
        if a["action"].string == "show" {
            guard let i = a["id"].int, let n = old.node(i) else { throw SkyError("unknown id", .invalid) }
            let now = try await view(app, visual: n.role == "seen")
            guard same(now.place, old.place), now.url == old.url, let n = now.same(as: n) else { throw SkyError("That control moved. Use look again.", .invalid) }
            await memory.keep(app, now)
            await x.point(n.center, n.label, false)
            return .done(n.label.isEmpty ? L("Hier", "Here") : n.label.clipped(60))
        }
        guard !planned.isEmpty else { throw SkyError("steps are required", .invalid) }
        // Menu paths become exact commands, so the rules below judge the real title.
        let list = planned.contains { if case .menu = $0 { true } else { false } } ? try await desktop.menus(app) : []
        var commands: [UINode] = []
        let steps = try planned.map { s -> Step in
            if case .menu(let p) = s {
                let c = try MenuCommand.find(p[0], in: list)
                guard c.enabled else { throw SkyError("The menu command \"\(c.path.joined(separator: " > "))\" is disabled right now.", .invalid) }
                commands.append(UINode(id: 0, role: "menuitem", label: c.title, actions: ["press"]))
                return .menu(c.path)
            }
            if case .scroll(-1, let n) = s {
                guard let m = Self.middle(old) else { throw SkyError("scroll needs an id here", .invalid) }
                return .scroll(m, n)
            }
            return s
        }
        let targets = try steps.compactMap { s -> UINode? in
            guard let i = s.target else { return nil }
            guard let n = old.node(i) else { throw SkyError("Unknown id \(i). Use look again.", .invalid) }
            if n.secure { throw SkyError(L("Passwortfelder füllst du bitte selbst aus.", "Please fill in password fields yourself."), .declined) }
            if case .write = s, !n.isField && n.role != "slider" { throw SkyError("Use write only on a field or slider.", .invalid) }
            if case .scroll = s { return nil }
            return n
        }
        let keys = steps.compactMap { if case .key(let k) = $0 { k } else { nil } }
        // Decide on what has the focus now, not on what had it when the planner looked.
        let present = keys.contains(where: { ["enter", "space", "backspace"].contains($0) }) ? try await desktop.snapshot(app) : old
        var known = old
        let focused = present.nodes.first(where: \.focused).flatMap { old.same(as: $0) }?.id
        for i in known.nodes.indices { known.nodes[i].focused = known.nodes[i].id == focused }
        let reason = Guard.reason(app: app.name, window: old.window, targets: targets + commands, keys: keys) ?? Guard.keyboard(steps, in: known)
        if let reason {
            let detail = steps.map { s -> String in
                let n = s.target.flatMap(old.node)?.label.clipped(50) ?? ""
                switch s { case .press, .double, .context: return "→ \(n)"; case .menu(let p): return "→ " + p.joined(separator: " › "); case .wait: return ""; case .write(_, let t, let e): return "\(n.isEmpty ? "" : n + ": ")„\(t.clipped(120))“\(e ? " ↩" : "")"; case .key(let k): return k; case .scroll: return "" }
            }.filter { !$0.isEmpty }.joined(separator: "\n")
            guard await x.confirm("\(app.name) · \(reason)\n\(detail)") else { throw SkyError(L("Abgebrochen.", "Cancelled."), .declined) }
        }

        let actionClock = Stopwatch()
        var current = old, before = old, restless: Set<String> = [], acted: [(Step, UINode?)] = []
        for (i, step) in steps.enumerated() {
            try Task.checkCancellation()
            let hands = x.handsOn()
            let front = await desktop.front()
            if front.pid != app.pid {
                // A person who switches apps wants the Mac back. A program that pushes itself forward does not end the job.
                if await tookOver(x) { throw Self.handover() }
                return ToolOutput("Step \(i + 1) not done, \(front.name) came to the front. Bring \(app.name) back with mac open_app, then look again.").without()
            }
            if case .wait(let text, let seconds) = step {
                // A text that never comes must not cost the whole time: once the window has settled, the planner decides again.
                let end = ContinuousClock.now + .seconds(seconds)
                var same = 0, last: Int?, found = text.isEmpty
                let term = text.folded
                var pause = 0
                while ContinuousClock.now < end {
                    try Task.checkCancellation()
                    if pause > 0 { try await Task.sleep(until: min(end, .now + .milliseconds(pause)), clock: .continuous) }
                    pause = min(pause + 75, 350)
                    guard hands == x.handsOn(), await desktop.front().pid == app.pid else { throw Self.handover() }
                    guard !text.isEmpty, let s = try? await desktop.snapshot(app) else { continue }
                    current = s
                    if s.window.folded.contains(term) || s.nodes.contains(where: { !$0.secure && ($0.label.folded.contains(term) || $0.value.folded.contains(term)) }) { found = true; break }
                    let signature = s.signature
                    same = signature == last ? same + 1 : 0; last = signature
                    if same >= Self.settled { break }
                }
                if !found {
                    await memory.keep(app, current, x.handsOn())
                    return ToolOutput("Wait condition not met. Remaining steps skipped.\n" + current.render()).without()
                }
                acted.append((step, nil))
                continue
            }
            // Look again right before acting. Nothing is clicked from a stale position.
            do { current = try await fresh(app, old, step) }
            catch let e as SkyError where e.kind == .message && old.place == 0 && step.target == nil {
                current = UISnapshot(app: app.name, nodes: [])
            }
            if i == 0 { restless = Effect.restless(old, current) }
            guard same(current.place, old.place) else {
                await memory.keep(app, current, x.handsOn())
                return ToolOutput("Step \(i + 1) not done, another window of \(app.name) is in front now. Go on only if it is the one the request is about.\n" + current.render()).without()
            }
            if old.url != current.url || (old.window != current.window && old.place != 0) {
                await memory.keep(app, current, x.handsOn())
                return ToolOutput("Step \(i + 1) not done, the page or document changed. Check the new state.\n" + current.render()).without()
            }
            if case .key = step, reason == nil, Guard.keyboard([step], in: current) != nil { throw Self.handover() }
            if let (prior, control) = acted.last, case .write(_, _, false) = prior,
               Effect.judge(prior, control, before: before, after: current) != .confirmed {
                await memory.keep(app, current, x.handsOn())
                return ToolOutput("Previous field not confirmed. Remaining steps skipped.\n" + current.render()).without()
            }
            var node: UINode?
            if let id = step.target, let planned = old.node(id) {
                guard let n = current.same(as: planned) else { await memory.keep(app, current); return ToolOutput("Step \(i + 1) not done, the control changed. Current state:\n" + current.render()).without() }
                guard n.enabled || { if case .scroll = step { true } else { false } }() else { return ToolOutput("Step \(i + 1) not done, \"\(n.label)\" is disabled.\n" + current.render()).without() }
                if n.secure { throw SkyError(L("Passwortfelder füllst du bitte selbst aus.", "Please fill in password fields yourself."), .declined) }
                if n.role == "seen", min(n.confidence, planned.confidence) < 0.65 {
                    return ToolOutput("Uncertain OCR target. Use an accessible control or a menu.").without()
                }
                if case .press = step, ["switch", "checkbox"].contains(n.role), n.selected != planned.selected {
                    await memory.keep(app, current, x.handsOn())
                    return ToolOutput("The switch already changed. Reassess, do not toggle blindly.\n" + current.render()).without()
                }
                node = n
                if case .scroll = step {} else { await x.point(n.center, n.label, true) }
            } else if current.nodes.contains(where: { $0.focused && $0.secure }) { throw SkyError(L("Passwortfelder füllst du bitte selbst aus.", "Please fill in password fields yourself."), .declined) }
            guard hands == x.handsOn(), await desktop.front().pid == app.pid, same(await desktop.window(app), old.place) else { throw Self.handover() }
            try Task.checkCancellation()
            before = current
            guard await desktop.perform(step, on: node) else {
                let s = try await view(app)
                await memory.keep(app, s, x.handsOn())
                return ToolOutput("Step \(i + 1) failed, the control does not respond or is covered. Try another way. State:\n" + s.render()).without()
            }
            acted.append((step, node))
        }
        // Wait for the interface to react instead of sleeping a fixed time.
        guard let (step, node) = acted.last else { throw SkyError("steps are required", .invalid) }
        var after = before, last = 0, effect = Effect.missing("")
        // Heavy pages take long to read and films never hold still, so time decides and not only the number of looks.
        let clock = Stopwatch()
        var reads = 0
        for delay in [18, 35, 65, 110, 170, 240, 310, 400] {
            if reads > 0, clock.ms > (effect.counts ? 500 : 1300) { break }
            try await Task.sleep(for: .milliseconds(delay))
            reads += 1
            let now = await desktop.front()
            if now.pid != app.pid {
                if await tookOver(x) { throw Self.handover() }
                after = (try? await view(now)) ?? UISnapshot(app: now.name, nodes: [])
                await memory.keep(now, after, x.handsOn())
                return ToolOutput("The front app is now \(now.name).\n" + after.render())
            }
            do { after = try await fresh(app, old, step) }
            catch is CancellationError { throw CancellationError() }
            catch {
                // Inaccessible, closed and timed-out windows are not proof.
                try Task.checkCancellation()
                if reads < 2 { continue }
                await memory.keep(app, UISnapshot(app: app.name, nodes: []), x.handsOn())
                return ToolOutput("Sent, but the window could not be read. Verify before continuing. Do not repeat.").without()
            }
            effect = Effect.judge(step, node, before: before, after: after, restless: restless)
            let s = after.signature(near: node, controlsOnly: true)
            if !effect.counts, reads >= 5, s == last, clock.ms >= 380, !after.partial, after.url.isEmpty { break }
            if effect == .confirmed, a["last"].bool == true || s == last { break }
            if effect == .changed, s == last { break }
            last = s
        }
        // Earlier fields of the same batch have to hold their text as well.
        if effect.counts {
            for (s, n) in acted.dropLast() {
                guard case .write(_, _, false) = s, let n else { continue }
                let e = Effect.judge(s, n, before: before, after: after)
                if !e.counts { effect = e }
            }
        }
        Trace.event("screen", ["ms": .int(actionClock.ms), "verify_ms": .int(clock.ms), "reads": .int(reads), "steps": .array(steps.map { .string($0.kind) }), "effect": .string(effect.word), "controls": .int(after.nodes.count(where: \.interactive))])
        await memory.keep(app, after, x.handsOn())
        let label = (commands.last ?? targets.last)?.label.clipped(60) ?? ""
        let name = label.isEmpty ? L("Erledigt", "Done") : label
        if case .missing(let why) = effect {
            return ToolOutput("Sent, but not confirmed: \(why). Do not claim success and do not blindly repeat it. State:\n" + after.render(), summary: name).without()
        }
        if a["last"].bool == true { return .done(name) }
        return ToolOutput("Done. New state:\n" + after.render(), summary: name)
    }
    /// Text read from the picture has to be read again before it may be used as a target.
    private func fresh(_ app: FrontApp, _ old: UISnapshot, _ step: Step) async throws -> UISnapshot {
        var s = try await desktop.snapshot(app)
        if let id = step.target, old.node(id)?.role == "seen", !s.nodes.contains(where: { $0.secure }), !PictureTool.keepsSecrets(app.name) {
            s.nodes += await desktop.sight(app)
        }
        try Task.checkCancellation()
        return s
    }
    /// A control in the middle of the main area, as the place to scroll.
    static func middle(_ s: UISnapshot) -> Int? {
        let all = s.nodes.contains { $0.page } ? s.nodes.filter(\.page) : s.nodes
        guard let first = all.first else { return nil }
        let box = all.dropFirst().reduce(first.frame) { $0.union($1.frame) }, p = CGPoint(x: box.minX + box.width * 0.62, y: box.midY)
        return all.min { hypot($0.center.x - p.x, $0.center.y - p.y) < hypot($1.center.x - p.x, $1.center.y - p.y) }?.id
    }
    /// Looks without any change after which waiting for a text ends early.
    static let settled = 8
    /// 0 means that the window is not known.
    private func same(_ a: Int, _ b: Int) -> Bool { b == 0 || a == b }
}

extension Optional where Wrapped: Sendable {
    func asyncMap<T>(_ f: (Wrapped) async -> T) async -> T? { if let self { await f(self) } else { nil } }
}
