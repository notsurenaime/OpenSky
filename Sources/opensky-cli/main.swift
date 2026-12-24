// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import OpenSkyCore

let cliKey = Secrets.modelKey()
let arguments = Array(CommandLine.arguments.dropFirst())

switch arguments.first {
case "eval":
    await evaluate(Int(arguments.dropFirst().first ?? "1") ?? 1, arguments.dropFirst(2).first)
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
default:
    print("opensky-cli \(OpenSky.version)\n  ask \"…\" [\"…\"] [--yes]   talk to the real assistant\n  connections              show connection health\n  eval [rounds] [filter]   score the planner against simulated devices")
}
