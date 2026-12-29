// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import Foundation
import Testing
@testable import OpenSkyCore

@Suite struct Basics {
    @Test func jsonIsStableAndRoundTrips() throws {
        let j: JSON = ["b": 1, "a": [true, nil, 1.5, "ü"], "c": ["y": 2, "x": 1]]
        #expect(j.text == #"{"a":[true,null,1.5,"ü"],"b":1,"c":{"x":1,"y":2}}"#)
        #expect(try JSON.parse(j.text) == j)
    }
    @Test func schemaRejectsWhatModelsGetWrong() throws {
        let s = Schema.object(["n": ["type": "integer", "minimum": 0, "maximum": 5], "k": Schema.choice(["a", "b"]), "l": Schema.list("")], ["k"])
        try Schema.check(["k": "a", "n": 3, "l": ["x"]], s)
        for bad: JSON in [[:], ["k": "c"], ["k": "a", "n": "3"], ["k": "a", "n": 9], ["k": "a", "z": 1], ["k": "a", "l": [1]], .null, "text"] {
            #expect(throws: SkyError.self) { try Schema.check(bad, s) }
        }
        #expect(Schema.tidy(["k": "a", "n": nil, "m": ""]) == ["k": "a"])
    }
    @Test func streamedToolCallsAreAssembled() throws {
        var a = StreamAssembler()
        for l in [#": comment"#, #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","function":{"name":"home","arguments":"{\"a"}}]}}]}"#,
                  #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\":1}"}},{"index":1,"id":"c2","function":{"name":"music","arguments":""}}]}}]}"#,
                  #"data: {"usage":{"prompt_tokens":10,"completion_tokens":2,"cost":0.5,"prompt_tokens_details":{"cached_tokens":8}},"choices":[]}"#, "data: [DONE]"] { _ = try a.line(l) }
        let c = a.finish()
        #expect(c.calls.map(\.name) == ["home", "music"] && c.calls[0].args == ["a": 1] && c.calls[1].args == [:])
        #expect(c.usage == Usage(prompt: 10, cached: 8, completion: 2, cost: 0.5))
        #expect(throws: SkyError.self) { var b = StreamAssembler(); _ = try b.line(#"data: {"error":{"message":"kaputt"}}"#) }
    }
    @Test func requestNeverSendsKeyOverPlainHTTP() throws {
        var c = ModelConfig(); c.baseURL = "http://evil.example/v1"
        let bad = c
        #expect(throws: SkyError.self) { try ChatClient(config: { bad }, key: { "k" }).request([], tools: .null) }
        c.baseURL = "http://localhost:11434/v1"
        let local = c
        let r = try ChatClient(config: { local }, key: { nil }).request([Message(.user, "x")], tools: .null)
        #expect(r.value(forHTTPHeaderField: "Authorization") == nil)
        let o = try JSON.parse(ChatClient(key: { "k" }).request([Message(.user, "x")], tools: .null).httpBody!)
        #expect(o["provider"]["data_collection"] == "deny")
    }
    @Test func redactsSecretsInDialog() {
        for s in ["mein Passwort ist hase", "sk-abcdefghijk", "PIN 1234", "4111 1111 1111 1111", "https://u:p@x.de"] { #expect(Trace.clean(.string(s)) == "[hidden]") }
        #expect(Trace.clean(["t": "Mach das Licht an"]) == ["t": "Mach das Licht an"])
    }
    @Test func spokenTextHasNoMarkdown() {
        #expect(Assistant.speakable("**Hallo** [Quelle](https://x.de) [1]\n- Punkt") == "Hallo Quelle\nPunkt")
    }
    @Test func onlyPublicPages() {
        #expect(WebSearch.publicURL("https://www.tagesschau.de/x") != nil)
        for u in ["http://a.de", "https://localhost", "https://192.168.0.1/", "https://ha.local", "https://x.ts.net", "https://u:p@a.de", "https://a.de:8443", "https://[::1]/", "file:///etc/passwd"] { #expect(WebSearch.publicURL(u) == nil, "\(u)") }
        for ip in ["10.0.0.1", "127.0.0.1", "172.20.1.1", "192.168.1.1", "169.254.1.1", "100.100.1.1", "::1", "fd00::1", "fe80::1", "::ffff:10.0.0.1", "0.0.0.0"] { #expect(ReadPage.isPrivate(ip), "\(ip)") }
        #expect(!ReadPage.isPrivate("93.184.216.34") && !ReadPage.isPrivate("2606:2800:220:1::1"))
    }
    @Test func extractsArticleText() {
        #expect(ReadPage.extract("<script>x()</script><nav>Menü</nav><p>Hallo &amp; <b>Welt</b></p>") == "Hallo & Welt")
    }
    @Test func timersFireAndCancel() async throws {
        let t = Timers(url: nil), fired = Box<[String]>([])
        await t.start { x in Task { await fired.change { $0.append(x.label) } } }
        _ = await t.add(seconds: 1, label: "Tee"); _ = await t.add(seconds: 1, label: "Nudeln")
        #expect(await t.cancel("nudel").count == 1)
        try await Task.sleep(for: .milliseconds(1250))
        #expect(await fired.value == ["Tee"]); #expect(await t.all.isEmpty)
    }
    @Test func meterStopsAtTheLimit() async throws {
        let m = Meter(url: nil)
        await m.add(Usage(cost: 1.5)); try await m.check(limit: 2)
        await m.add(Usage(cost: 0.6))
        await #expect(throws: SkyError.self) { try await m.check(limit: 2) }
        try await m.check(limit: 0)
    }
}

@Suite struct HomeTests {
    @Test func mirrorsRoomsAliasesAndHides() async throws {
        let h = try await connected(.standard())
        #expect(await h.inventory() == "light: Tischlampe (Arbeitszimmer), Deckenlampe (Wohnzimmer), Stehlampe (Wohnzimmer)\nswitch: Server")
        #expect(await h.lightsLine() == "Tischlampe off, Deckenlampe 50%, Stehlampe off")
        #expect(try await h.resolve(["die große Lampe"], domains: ["light"]).map(\.id) == ["light.decke"])
        #expect(Set(try await h.resolve(["Wohnzimmer"], domains: ["light"]).map(\.id)) == ["light.decke", "light.steh"])
        await #expect(throws: SkyError.self) { try await h.resolve(["Gartenlampe"], domains: ["light"]) }
        await h.stop()
    }
    @Test func honoursExposedEntities() async throws {
        let f = FakeHome.standard(); f.exposed = ["light.tisch"]
        let h = try await connected(f)
        #expect(await h.entities().map(\.id) == ["light.tisch"])
        await h.stop()
    }
    @Test func dimsAndConfirmsFromPushedState() async throws {
        let f = FakeHome.standard(), h = try await connected(f), t = HomeTool(h)
        let r = try await t.run(["action": "dim", "targets": ["Tischlampe"], "value": 30], ToolContext())
        #expect(r.final && r.summary == "Tischlampe · 30 %")
        #expect(f.services.count == 1 && f.services[0]["service_data"]["brightness_pct"] == 30)
        // One call for a whole room.
        _ = try await t.run(["action": "off", "targets": ["Wohnzimmer"]], ToolContext())
        #expect(f.services.count == 2 && f.services[1]["target"]["entity_id"].array?.count == 2)
        await h.stop()
    }
    @Test func relativeChangeStartsFromLiveValue() async throws {
        let f = FakeHome.standard(), h = try await connected(f)
        _ = try await HomeTool(h).run(["action": "change", "targets": ["Deckenlampe"], "value": -20], ToolContext())
        #expect(f.services[0]["service_data"]["brightness_pct"] == 30)
        await h.stop()
    }
    @Test func neverClaimsSuccessWithoutConfirmationAndNeverRepeats() async throws {
        let f = FakeHome.standard(); f.obey = false
        let h = try await connected(f)
        await #expect(throws: SkyError.self) { try await HomeTool(h).run(["action": "on", "targets": ["Tischlampe"]], ToolContext()) }
        #expect(f.services.count == 1)
        await h.stop()
    }
    @Test func validatesValues() async throws {
        let f = FakeHome.standard(), h = try await connected(f), t = HomeTool(h)
        for bad: JSON in [["action": "dim", "targets": ["Tischlampe"]], ["action": "dim", "targets": ["Tischlampe"], "value": 130], ["action": "on", "targets": []], ["action": "on"], ["action": "color", "targets": ["Tischlampe"]], ["action": "on", "targets": ["Temperatur"]]] {
            await #expect(throws: SkyError.self) { try await t.run(bad, ToolContext()) }
        }
        #expect(f.services.isEmpty)
        await h.stop()
    }
    @Test func switchesNeedConfirmationLightsDoNot() async throws {
        let h = try await connected(.standard()), t = HomeTool(h)
        #expect(await t.risk(["action": "off", "targets": ["Server"]]) != .routine)
        #expect(await t.risk(["action": "off", "targets": ["Tischlampe"]]) == .routine)
        await h.stop()
    }
    @Test func readsSensors() async throws {
        let h = try await connected(.standard())
        let r = try await HomeTool(h).run(["action": "status", "domain": "sensor"], ToolContext())
        #expect(r.text == "Temperatur: 21.4 °C" && !r.final)
        #expect(try await HomeTool(h).run(["action": "status", "domain": "person"], ToolContext()).text.hasPrefix("No matching"))
        await h.stop()
    }
    @Test func reconnectsAfterDrop() async throws {
        let first = FakeHome.standard(), second = FakeHome.standard(), n = Box(0)
        second.states["light.tisch"] = ("on", ["friendly_name": "Tischlampe"])
        let sockets = Sockets([first, second])
        let h = HomeAssistant(socket: { _ in sockets.next() }, token: { _ in "t" })
        await h.start("ha.example"); try await h.waitUntilReady()
        first.close()
        for _ in 0..<100 { if await h.lightsLine().contains("Tischlampe on") { await n.set(1); break }; try await Task.sleep(for: .milliseconds(10)) }
        #expect(await n.value == 1)
        await h.stop()
    }
    @Test func rejectedSignInDoesNotLoop() async throws {
        let f = FakeHome.standard(); f.rejects = true
        let h = HomeAssistant(socket: { _ in f }, token: { _ in "t" })
        await h.start("https://ha.example")
        await #expect(throws: SkyError.self) { try await h.waitUntilReady() }
        #expect(await h.state == .signedOut)
    }
    @Test func normalisesAddresses() {
        #expect(HomeAssistant.normalize(" ha.example:8123/lovelace?x=1 ")?.absoluteString == "https://ha.example:8123")
        #expect(HomeAssistant.normalize("ftp://x") == nil && HomeAssistant.normalize("") == nil)
    }
}
final class Sockets: @unchecked Sendable { private var s: [FakeHome]; private let l = NSLock(); init(_ s: [FakeHome]) { self.s = s }
    func next() -> FakeHome { l.lock(); defer { l.unlock() }; return s.count > 1 ? s.removeFirst() : s[0] } }

@Suite struct MCPTests {
    static let tools: JSON = [["name": "status", "description": "Zustand lesen", "inputSchema": ["type": "object"], "annotations": ["readOnlyHint": true]],
                              ["name": "delete_all", "description": "Alles löschen", "inputSchema": ["type": "object", "properties": ["sure": ["type": "boolean"]], "required": ["sure"], "additionalProperties": false]]]
    @Test func readsAreRetriedWritesAreNot() async throws {
        let first = FakeMCP(Self.tools), c = MCPClient(ServerConfig(id: "x"), transport: { _ in first })
        try await c.connect()
        first.dieOnNext = true
        #expect(try await c.call("status", [:], replaySafe: true).text == "{\"ok\":true}")
        #expect(first.calls.count == 2)
        first.dieOnNext = true
        await #expect(throws: SkyError.self) { try await c.call("delete_all", [:]) }
        #expect(first.calls.count == 3)
    }
    @Test func slowServersTimeOut() async throws {
        let f = FakeMCP(Self.tools), c = MCPClient(ServerConfig(id: "x"), transport: { _ in f })
        try await c.connect(); f.silent = true
        await #expect(throws: SkyError.self) { try await c.call("status", [:], timeout: 0.05) }
    }
    @Test func longTailSearchAndConsent() async throws {
        let f = FakeMCP(Self.tools)
        let c = Connections(cache: nil) { MCPClient($0, transport: { _ in f }) }
        await c.configure([ServerConfig(id: "demo", title: "Demo")])
        for _ in 0..<100 where await c.tool("demo/status") == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await c.search("Zustand").first?.id == "demo/status")
        let use = UseTool(c)
        #expect(await use.risk(["id": "demo/status"]) == .routine)
        #expect(await use.risk(["id": "demo/delete_all", "args": ["sure": true]]) != .routine)
        await #expect(throws: SkyError.self) { try await use.run(["id": "demo/delete_all", "args": ["egal": 1]], ToolContext()) }
        await #expect(throws: SkyError.self) { try await use.run(["id": "demo/nix"], ToolContext()) }
        #expect(f.calls.isEmpty)
        await c.shutdown()
    }
    @Test func realProcessTransport() async throws {
        let script = "import sys,json\nfor l in sys.stdin:\n m=json.loads(l)\n if 'id' in m: print(json.dumps({'jsonrpc':'2.0','id':m['id'],'result':{'tools':[{'name':'t','inputSchema':{}}]} if m['method']=='tools/list' else {'content':[{'type':'text','text':'hi'}]}}),flush=True)"
        let c = MCPClient(ServerConfig(id: "py", command: "/usr/bin/python3", args: ["-c", script]))
        // Other tests end all children while this one runs.
        let text = try await StdioTransport.$children.withValue(.init()) { try await c.call("t", [:]).text }
        #expect(text == "hi")
        await c.disconnect()
        await #expect(throws: SkyError.self) { try await MCPClient(ServerConfig(id: "no", command: "/does/not/exist")).connect() }
    }
}

@Suite struct PlanTests {
    let light = [ToolCall(id: "1", name: "home", arguments: "{}")]
    @Test func onlySelfContainedSentences() {
        for s in ["Mach das Licht aus", "Tischlampe auf 30 Prozent", "Pause", "turn on the lamp"] { #expect(PlanCache.selfContained(s), "\(s)") }
        for s in ["Mach das aus", "nochmal", "die andere", "mach es heller", "Stehlampe auch", "turn that off", "mach die bitte an"] { #expect(!PlanCache.selfContained(s), "\(s)") }
    }
    @Test func politenessDoesNotMatterButTheWorldDoes() async {
        let p = PlanCache(url: nil)
        await p.store("Mach das Licht aus", light, world: "a")
        #expect(await p.lookup("mach bitte das Licht aus!", world: "a") == light)
        #expect(await p.lookup("Mach das Licht aus", world: "b") == nil)
        #expect(await p.lookup("Mach das Licht an", world: "a") == nil)
        _ = await p.lookup("Mach das Licht aus", world: "a"); await p.forgetLast()
        #expect(await p.lookup("Mach das Licht aus", world: "a") == nil)
    }
}

@Suite struct AssistantTests {
    @Test func actionsFinishWithoutASecondModelCall() async {
        let m = ScriptedModel([call("probe", ["x": 1])]), p = Probe()
        let r = await Assistant(model: m, tools: [p]).run("los", app: FrontApp())
        #expect(r.kind == .done && r.text == "fertig" && r.modelCalls == 1)
        #expect(await p.runs.value == 1)
    }
    @Test func moreKeepsGoing() async {
        let m = ScriptedModel([call("probe", ["x": 1, "more": true]), call("probe", ["x": 2])]), p = Probe()
        let r = await Assistant(model: m, tools: [p]).run("los", app: FrontApp())
        #expect(r.modelCalls == 2); #expect(await p.runs.value == 2)
    }
    @Test func secondTimeIsFreeAndCorrectionForgets() async {
        let m = ScriptedModel([call("probe"), call("probe"), call("probe")]), p = Probe(), cache = PlanCache(url: nil)
        let a = Assistant(model: m, tools: [p], plans: cache)
        #expect(await a.run("Licht aus", app: FrontApp()).fromCache == false)
        await a.reset()
        let r = await a.run("Licht bitte aus", app: FrontApp())
        #expect(r.fromCache && r.modelCalls == 0 && r.usage.cost == 0)
        await a.corrected(); await a.reset()
        #expect(await a.run("Licht aus", app: FrontApp()).fromCache == false)
    }
    @Test func screenAndTimeDependentPlansAreNotCached() async {
        let m = ScriptedModel([call("probe"), call("probe")]); var p = Probe(); p.steady = false
        let a = Assistant(model: m, tools: [p], plans: PlanCache(url: nil))
        _ = await a.run("Licht aus", app: FrontApp()); await a.reset()
        #expect(await a.run("Licht aus", app: FrontApp()).fromCache == false)
    }
    @Test func speculationIsReusedOnlyForTheSameWords() async throws {
        let m = ScriptedModel([call("probe"), Completion(text: "Neu")], delay: .milliseconds(30)), p = Probe()
        let a = Assistant(model: m, tools: [p])
        await a.anticipate("Licht aus", app: FrontApp())
        #expect(await p.runs.value == 0)
        let r = await a.run("Licht aus.", app: FrontApp())
        #expect(r.speculative && r.kind == .done); #expect(await m.asked.count == 1)
        await a.anticipate("Licht", app: FrontApp())
        let s = await a.run("Wie geht's?", app: FrontApp())
        #expect(!s.speculative); #expect(await p.runs.value == 1)
    }
    @Test func aGuessedAnswerIsShownWithoutWaiting() async throws {
        let m = ScriptedModel([Completion(text: "Sonnig.")]), a = Assistant(model: m, tools: [])
        await a.anticipate("Wie wird das Wetter?", app: FrontApp())
        try await Task.sleep(for: .milliseconds(30))
        let shown = Relay(); var h = Hooks(); h.onText = { shown.add($0) }
        let r = await a.run("Wie wird das Wetter", app: FrontApp(), hooks: h)
        #expect(r.speculative && r.text == "Sonnig." && shown.all == ["Sonnig."])
    }
    @Test func refusedStepsDoNotRun() async {
        let m = ScriptedModel([call("probe")]); var p = Probe(); p.danger = "Alles löschen"
        let asked = Box("")
        var h = Hooks(); h.confirm = { q in await asked.set(q); return false }
        let r = await Assistant(model: m, tools: [p]).run("los", app: FrontApp(), hooks: h)
        #expect(await asked.value == "Alles löschen"); #expect(await p.runs.value == 0); #expect(r.text == L("Abgebrochen", "Cancelled"))
    }
    @Test func invalidArgumentsGoBackToTheModel() async {
        let m = ScriptedModel([call("probe", ["x": "eins"]), call("nix"), call("probe", ["x": 1])]), p = Probe()
        let r = await Assistant(model: m, tools: [p]).run("los", app: FrontApp())
        #expect(r.kind == .done && r.modelCalls == 3); #expect(await p.runs.value == 1)
    }
    @Test func brokenConnectionEndsTheTurnAtOnce() async {
        let m = ScriptedModel([call("probe"), Completion(text: "x")]); var p = Probe(); p.body = { _ in throw SkyError("Offline.", .offline) }
        let r = await Assistant(model: m, tools: [p]).run("los", app: FrontApp())
        #expect(r.kind == .failed && r.text == "Offline." && r.modelCalls == 1)
    }
    @Test func identicalChangeRunsOnce() async {
        let c = ToolCall(id: "1", name: "probe", arguments: "{\"x\":1}"), d = ToolCall(id: "2", name: "probe", arguments: "{\"x\":1}")
        let m = ScriptedModel([Completion(calls: [c, d]), Completion(text: "Gut")]), p = Probe()
        _ = await Assistant(model: m, tools: [p]).run("los", app: FrontApp())
        #expect(await p.runs.value == 1)
    }
    @Test func historyStaysValidAfterInterruption() async throws {
        let m = ScriptedModel([call("probe", id: "a"), Completion(text: "Ja")]); var p = Probe(); p.body = { _ in try await Task.sleep(for: .seconds(5)); return .done("") }
        let a = Assistant(model: m, tools: [p])
        let t = Task { await a.run("los", app: FrontApp()) }
        try await Task.sleep(for: .milliseconds(60)); t.cancel()
        #expect(await t.value.kind == .silent)
        _ = await a.run("weiter", app: FrontApp())
        let h = await m.asked.last!
        // Every call has exactly one answer, and roles alternate the way providers require.
        for (i, x) in h.enumerated() where !x.calls.isEmpty { #expect(h[i + 1].role == .tool && h[i + 1].callID == x.calls[0].id) }
        #expect(h.last?.role == .user && h[h.count - 2].role == .assistant)
    }
    @Test func overheardSpeechLeavesNoTrace() async {
        let m = ScriptedModel([call("stay_silent"), Completion(text: "Hallo")])
        let a = Assistant(model: m, tools: [])
        #expect(await a.run("Lisa, komm mal", app: FrontApp(), overheard: true).kind == .silent)
        #expect(await a.turns == 0)
        _ = await a.run("Hallo", app: FrontApp())
        #expect(await !m.asked[1].contains { $0.text.contains("Lisa") })
    }
    @Test func promptPrefixIsIdenticalAcrossTurns() async {
        let m = ScriptedModel([Completion(text: "A"), Completion(text: "B")]), live = Box(0)
        let a = Assistant(model: m, tools: []) { await live.change { $0 += 1 }; return .init(stable: "HOME x", live: "LIGHTS \(await live.value)") }
        _ = await a.run("eins", app: FrontApp()); _ = await a.run("zwei", app: FrontApp())
        let q = await m.asked
        #expect(Array(q[1].prefix(q[0].count)) == q[0])
        #expect(!q[0][0].text.contains("LIGHTS 1"))
    }
}

@Suite struct ScreenTests {
    static func page() -> UISnapshot {
        func f(_ y: Double) -> CGRect { CGRect(x: 10, y: y, width: 100, height: 20) }
        return UISnapshot(app: "Safari", window: "Shop", url: "https://shop.example", nodes: [
            UINode(id: 1, role: "field", label: "Adresse", frame: f(0), actions: ["click"]), UINode(id: 2, role: "link", label: "Profil", frame: f(40), actions: ["press"], page: true),
            UINode(id: 3, role: "button", label: "Jetzt kaufen", frame: f(80), actions: ["press"], page: true), UINode(id: 4, role: "search", label: "Suche", frame: f(120), actions: ["click"], page: true),
            UINode(id: 5, role: "field", label: "Passwort", frame: f(160), secure: true, page: true), UINode(id: 6, role: "text", label: "Willkommen", frame: f(200), page: true)])
    }
    @Test func rendersPageFirstAndHidesSecrets() {
        let t = Self.page().render()
        #expect(t.range(of: "PAGE")!.lowerBound < t.range(of: "TOOLBAR")!.lowerBound)
        #expect(t.contains("5 field \"Passwort\" [protected]") && t.contains("\"Willkommen\""))
    }
    @Test func pressesAndReportsNewState() async throws {
        let d = FakeDesktop(Self.page()) { _, s in s.window = "Profil" }, t = ScreenTool(d)
        await #expect(throws: SkyError.self) { try await t.run(["action": "act", "steps": [["do": "press", "id": 2]]], ToolContext()) }
        _ = try await t.run(["action": "look"], ToolContext())
        let r = try await t.run(["action": "act", "steps": [["do": "press", "id": 2]], "last": true], ToolContext())
        #expect(r.final && r.summary == "Profil"); #expect(await d.log == [.press(2)])
    }
    @Test func nothingHappenedIsNotSuccess() async throws {
        let d = FakeDesktop(Self.page()), t = ScreenTool(d)
        _ = try await t.run(["action": "look"], ToolContext())
        let r = try await t.run(["action": "act", "steps": [["do": "press", "id": 2]], "last": true], ToolContext())
        #expect(!r.final && r.text.contains("nothing visible changed") && r.text.contains("not confirmed"))
    }
    @Test func riskyTargetsNeedAYes() async throws {
        let d = FakeDesktop(Self.page()), t = ScreenTool(d)
        _ = try await t.run(["action": "look"], ToolContext())
        await #expect(throws: SkyError.self) { try await t.run(["action": "act", "steps": [["do": "press", "id": 3]]], ToolContext(confirm: { _ in false })) }
        #expect(await d.log.isEmpty)
        _ = try await t.run(["action": "act", "steps": [["do": "press", "id": 3]]], ToolContext(confirm: { $0.contains("Jetzt kaufen") }))
        #expect(await d.log.count == 1)
    }
    @Test func searchMaySubmitOtherFieldsAsk() async throws {
        let d = FakeDesktop(Self.page()) { _, s in s.window = "x" }, t = ScreenTool(d)
        _ = try await t.run(["action": "look"], ToolContext())
        _ = try await t.run(["action": "act", "steps": [["do": "write", "id": 4, "text": "Schuhe", "submit": true]]], ToolContext())
        await #expect(throws: SkyError.self) { try await t.run(["action": "act", "steps": [["do": "write", "id": 1, "text": "x", "submit": true]]], ToolContext()) }
        #expect(await d.log.count == 1)
    }
    @Test func passwordsMovedTargetsAndTakeover() async throws {
        let d = FakeDesktop(Self.page()), t = ScreenTool(d)
        _ = try await t.run(["action": "look"], ToolContext())
        await #expect(throws: SkyError.self) { try await t.run(["action": "act", "steps": [["do": "write", "id": 5, "text": "x"]]], ToolContext(confirm: { _ in true })) }
        let n = Hand()
        await #expect(throws: SkyError.self) { try await t.run(["action": "act", "steps": [["do": "press", "id": 2]]], ToolContext(point: { _, _, _ in n.bump() }, handsOn: { n.get() })) }
        await d.edit { $0.nodes.removeAll { $0.id == 2 } }
        #expect(try await t.run(["action": "act", "steps": [["do": "press", "id": 2]]], ToolContext()).text.hasPrefix("Step 1 not done"))
        #expect(await d.log.isEmpty)
    }
    @Test func showNeverClicks() async throws {
        let d = FakeDesktop(Self.page()), t = ScreenTool(d), at = Box(CGPoint.zero)
        _ = try await t.run(["action": "look"], ToolContext())
        _ = try await t.run(["action": "show", "id": 3], ToolContext(point: { p, _, click in if !click { await at.set(p) } }))
        #expect(await at.value == CGPoint(x: 60, y: 90)); #expect(await d.log.isEmpty)
    }
    @Test func protectedAppsAndShortcuts() {
        #expect(Guard.reason(app: "Terminal", targets: [], keys: []) != nil)
        #expect(Guard.reason(app: "Safari", targets: [], keys: ["cmd+q"]) != nil)
        #expect(Guard.reason(app: "Safari", targets: [], keys: ["cmd+f", "escape"]) == nil)
        #expect(Input.normalize("Command + F") == "cmd+f" && Input.normalize("cmd+nix") == nil)
    }
}
final class Hand: @unchecked Sendable { private var n = 0; private let l = NSLock(); func bump() { l.lock(); n += 1; l.unlock() }; func get() -> Int { l.lock(); defer { l.unlock() }; return n } }

@Suite struct ImporterTests {
    @Test func readsCodexServers() throws {
        let f = Importer.codex("""
        model = "x"
        [mcp_servers.tools]
        command = "/usr/bin/python3" # comment
        args = [
          "-B", 'a b.py',
        ]
        enabled = true
        [mcp_servers.tools.env]
        MODE = "fast"
        API_TOKEN = "s3cret"
        [mcp_servers.tools.tools.status]
        approval_mode = "approve"
        [mcp_servers."log server"]
        url = "https://example.com/mcp"
        http_headers = { Authorization = "Bearer abc" }
        [mcp_servers.off]
        command = "x"
        enabled = false
        [other]
        command = "no"
        """)
        #expect(f.map(\.id) == ["tools", "log-server"])
        #expect(f[0].config.command == "/usr/bin/python3" && f[0].config.args == ["-B", "a b.py"])
        #expect(f[0].config.env == nil && f[0].needsKeychain)
        #expect(f[1].config.url == "https://example.com/mcp" && f[1].needsKeychain)
        // Secrets must never reach the settings file.
        for x in f { let t = String(decoding: try JSONEncoder().encode(x.config), as: UTF8.self); #expect(!t.contains("s3cret") && !t.contains("abc")) }
    }
}

final class Relay: @unchecked Sendable { private let l = NSLock(); private var v: [String] = []; func add(_ s: String) { l.withLock { v.append(s) } }; var all: [String] { l.withLock { v } } }
