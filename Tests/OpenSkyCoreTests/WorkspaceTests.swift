// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Testing

@testable import OpenSkyCore

@Suite struct WorkspaceTests {
    @Test func lifeScope() throws {
        #expect(try LifeLog.arguments("2026-03-29", 1, "day")["end"].string == "2026-03-30")
        #expect(throws: SkyError.self) { try LifeLog.arguments("2026-10-25", 32, "app") }
        #expect(throws: SkyError.self) { try LifeLog.arguments("2026-10-25", 2, "title") }
        #expect(throws: SkyError.self) { try LifeLog.arguments("2026-02-31", 1, "device") }
        let rows = try LifeLog.decode(["result": [["key": "Example", "minutes": 32, "extra": "private"]]])
        #expect(rows.count == 1 && !rows[0].contains("private"))
    }
    @Test func projects() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["Alpha", "Alpha 2"] { Paths.ensure(root.appendingPathComponent(name)) }
        try Data("error: compiler test".utf8).write(to: root.appendingPathComponent("Alpha/build.log"))
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("outside"), withDestinationURL: root.deletingLastPathComponent())
        let index = WorkspaceIndex(roots: [root])
        #expect(await index.find("outside", projectOnly: true).isEmpty)
        #expect(await index.find("Datenschutz").first?.kind == .setting)
        await #expect(throws: SkyError.self) { try await index.resolve("Alp") }
        #expect(try await index.inspect("Alpha").contains("compiler test"))
        let model = ScriptedModel([call("workspace", ["action": "inspect", "query": "Alpha"]), Completion(text: "compiler test")])
        let bot = Assistant(model: model, tools: [WorkspaceTool(index: index)])
        var hooks = Hooks()
        hooks.confirm = { _ in true }
        let reply = await bot.run("Analyse", app: FrontApp(), hooks: hooks)
        #expect(reply.modelCalls == 2)
        #expect(await model.asked.last?.contains(where: { $0.role == .tool && $0.text.contains("compiler test") }) == true)
    }
    @Test func queue() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("jobs.json")
        let m = ScriptedModel(
            [Completion(text: "Eins"), Completion(text: "Zwei"), Completion(text: "Drei")], delay: .milliseconds(200))
        let q = JobQueue(model: m, tools: [], meter: Meter(url: nil), location: url)
        let first = try await q.submit("A")
        _ = try await q.submit("B")
        _ = try await q.submit("C")
        #expect(await q.all.map(\.state) == [.running, .running, .queued])
        let q2 = JobQueue(model: m, tools: [], meter: Meter(url: nil), location: url)
        #expect(await q2.all.allSatisfy { $0.state == .interrupted })
        #expect(await q.cancel(first.id))
        for _ in 0..<100 where await q.all.contains(where: \.active) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(await q.all.map(\.state) == [.cancelled, .done, .done])
        await q.remove(first.id)
        #expect(await q.all.count == 2)
        await #expect(throws: SkyError.self) { try await q.submit("password abc") }
    }
    @Test func liveWorkspace() async throws {
        guard ProcessInfo.processInfo.environment["SKY_WORKSPACE_SMOKE"] == "1",
            ProcessInfo.processInfo.environment["OPENSKY_HOME"] != nil
        else { return }
        let index = WorkspaceIndex()
        let cold = Stopwatch()
        await index.refresh()
        print("Index build ms", cold.ms)
        var times = [Double]()
        for _ in 1...100 {
            let start = DispatchTime.now()
            let hits = await index.find("OpenSky")
            times.append(Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6)
            #expect(hits.first?.kind == .project)
        }
        print("Search p50 / p90 ms", times.sorted()[49], times.sorted()[89])
        let deep = Stopwatch()
        let hits = await WorkspaceIndex.spotlight("OpenSky")
        print("Spotlight ms / hits", deep.ms, hits.count)
        let rebuild = Stopwatch()
        await index.warmFiles()
        print("Source build ms", rebuild.ms)
        var fileTimes = [Double]()
        for _ in 1...30 {
            let time = DispatchTime.now()
            let files = await index.find("WorkspaceIndex")
            fileTimes.append(Double(DispatchTime.now().uptimeNanoseconds - time.uptimeNanoseconds) / 1e6)
            #expect(files.contains(where: { $0.title == "WorkspaceIndex.swift" }))
        }
        print("Source p50 / p90 ms", fileTimes.sorted()[14], fileTimes.sorted()[26])
        let watch = Stopwatch()
        let result = try await index.inspect("OpenSky")
        print("Project ms", watch.ms)
        #expect(!result.contains("nicht verfügbar"))
        #expect(result.contains("WorkspaceIndex.swift"))
        Settings.update { $0.lifeEnabled = true }
        defer { Settings.update { $0.lifeEnabled = false } }
        let rows = try await LifeLog.usage(LifeLog.day(Date().addingTimeInterval(-86400)), group: "app")
        print("Lifelog rows", rows.count)
        #expect(!rows.isEmpty)
    }
}

extension WorkspaceTests {
    @Test func joinedReads() async {
        let probe = Probe(name: "web_search", body: { _ in ToolOutput("record") })
        let calls = call("web_search", ["x": 1]).calls + call("web_search", ["x": 1]).calls
        let model = ScriptedModel([Completion(calls: calls), Completion(text: "Okay")])
        let bot = Assistant(model: model, tools: [probe])
        let reply = await bot.run("test", app: FrontApp())
        #expect(reply.modelCalls == 2)
        #expect(await probe.runs.value == 1)
        #expect(await model.asked.last?.filter({ $0.role == .tool }).count == 2)
    }
    @Test func transientReadOnly() async {
        for name in ["web_search", "probe"] {
            let probe = Probe(name: name, body: { _ in throw SkyError("offline", .offline) })
            let bot = Assistant(model: ScriptedModel([call(name)]), tools: [probe])
            _ = await bot.run("test", app: FrontApp())
            #expect(await probe.runs.value == (name == "probe" ? 1 : 2))
        }
    }
    @Test func deniedInspection() async {
        let model = ScriptedModel([call("workspace", ["action": "inspect", "query": "Test"])])
        let bot = Assistant(model: model, tools: [WorkspaceTool(index: WorkspaceIndex(roots: []))])
        let reply = await bot.run("Analyse", app: FrontApp())
        #expect(reply.stopped)
        #expect(reply.modelCalls == 1)
    }
    @Test func budgetPerStep() async {
        let meter = Meter(url: nil)
        var completion = call("web_search")
        completion.usage.cost = 100
        let bot = Assistant(
            model: ScriptedModel([completion, Completion(text: "ignored")]),
            tools: [Probe(name: "web_search", body: { _ in ToolOutput("ok") })], meter: meter)
        let r = await bot.run("test", app: FrontApp())
        #expect(r.modelCalls == 1)
        #expect(r.kind == .failed)
    }
}

extension WorkspaceTests {
    @Test func deepFileSearch() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let src = root.appendingPathComponent("Projekt/Sources")
        Paths.ensure(src)
        Paths.ensure(root.appendingPathComponent("Projekt/node_modules"))
        try Data().write(to: src.appendingPathComponent("Grüße_101.swift"))
        try Data().write(to: root.appendingPathComponent("Projekt/node_modules/NotIndexed.txt"))
        let index = WorkspaceIndex(roots: [root])
        await index.warmFiles()
        #expect(await index.find("Grusse 101").first?.title == "Grüße_101.swift")
        #expect(await index.find("notindexed").isEmpty)
    }
    @Test func backgroundWithoutWeb() async throws {
        let probe = Probe(name: "web_search")
        let m = ScriptedModel([call("web_search"), Completion(text: "Okay")])
        let q = JobQueue(model: m, tools: [probe], meter: Meter(url: nil))
        try await q.submit("A")
        for _ in 0..<100 where await q.all.contains(where: \.active) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await probe.runs.value == 0)
    }
}
