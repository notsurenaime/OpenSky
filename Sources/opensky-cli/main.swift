// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import Foundation
import OpenSkyCore

let arguments = Array(CommandLine.arguments.dropFirst())
// Pretended requests must not end up between the real ones.
Trace.separate("cli-")

let cliKey = arguments.first == "report" ? nil : Secrets.modelKey()

switch arguments.first {
case "report":
    // report [hours]   what the logs say about real use, 24 hours by default
    print(Report.make(hours: arguments.dropFirst().first.flatMap(Double.init) ?? 24))
case "eval":
    await evaluate(Int(arguments.dropFirst().first ?? "1") ?? 1, arguments.dropFirst(2).first)
case "jobs":
    // jobs [filter]   long jobs on a pretended Mac
    await evaluateJobs(arguments.dropFirst().first, model: nil)
case "ask":
    // Runs the real engine. Risky steps are declined unless --yes is given.
    let yes = arguments.contains("--yes"), say = arguments.dropFirst().filter { !$0.hasPrefix("--") }
    let e = Engine()
    await e.start()
    try? await Task.sleep(for: .milliseconds(1200))
    await e.prime()
    for s in say {
        var h = Hooks()
        h.confirm = { print("  ?", $0, yes ? "→ yes" : "→ no"); return yes }
        h.onTool = { print("  ·", $0) }
        let r = await e.assistant.run(s, app: await MacDesktop().front(), hooks: h)
        print("[\(r.kind) \(r.ms) ms, \(r.modelCalls) model, cached \(r.usage.cached)/\(r.usage.prompt)]", r.text)
    }
    await e.stop()
case "connections":
    let e = Engine()
    await e.start()
    try? await Task.sleep(for: .seconds(4))
    for h in await e.connections.health() { print(h.title, h.state, "\(h.tools) tools", h.role ?? "") }
    print("Home Assistant:", await e.home.state)
    await e.stop()
case "sight":
    // Takes both pictures and only prints their sizes. Nothing is kept or sent.
    _ = NSApplication.shared
    let c = MacCamera(), app = await MacDesktop().front(), clock = ContinuousClock()
    print("allowed:", await c.allowed())
    for whole in [false, true] {
        let t = clock.now, i = whole ? await c.screen(app, limit: 1800, hideSecrets: true) : await c.window(app, limit: 1800), link = i.flatMap(Picture.link)
        print(whole ? "screen" : "window", i.map { "\($0.width)x\($0.height)" } ?? "–", "\((link?.count ?? 0) / 1024) KB", clock.now - t)
    }
case "voices":
    // voices <dir> <fast|exact> <wake,wake> <phrase>…
    let a = Array(arguments.dropFirst())
    try await hearing(Array(a.dropFirst(3)), wake: a[2].components(separatedBy: ","), fast: a[1] == "fast", dir: URL(fileURLWithPath: a[0]))
case "meant":
    // meant [correct] <last exchange> <sentence>…   what the model on this Mac thinks about overheard speech
    if arguments[1] == "correct" { for s in arguments.dropFirst(3) { print(await Attention.corrects(s, request: arguments[2]).map { $0 ? "yes" : "no " } ?? "?  ", s) }; break }
    for s in arguments.dropFirst(2) { print(await Attention.addressed(s, context: arguments[1]).map { $0 ? "yes" : "no " } ?? "?  ", s) }
case "hear":
    // hear [--doze] <file> [wake words…]   --doze starts after a quiet while, as in daily use
    let a = arguments.dropFirst().filter { $0 != "--doze" }, wake = Array(a.dropFirst())
    let v = try await listen(a[0], wake: wake, hints: wake, doze: arguments.contains("--doze") ? 3 : 0)
    print(v.raw.joined(separator: "\n")); print("woke \(v.woke) commit \(v.commit ?? "–") delay \(v.delay) ms guess lead \(v.guessLead) ms")
default:
    print("opensky-cli \(OpenSky.version)\n  ask \"…\" [\"…\"] [--yes]   talk to the real assistant\n  report [hours]           sum up the logs of real use\n  connections              show connection health\n  hear <file> [wake …]     run a recording through the voice pipeline\n  eval [rounds] [filter]   score the planner against simulated devices")
}
