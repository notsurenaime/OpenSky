// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Testing
@testable import OpenSkyCore

@Suite struct PrecisionTests {
    private let press: JSON = ["action":"act","steps":[["do":"press","id":1]],"last":true]
    private let look: JSON = ["action":"look"]

    @Test func sameLabelDifferentIdentifier() async throws {
        var scene = EffectTests.window
        scene.nodes[0].identifier = "a"
        let d = FakeDesktop(scene), tool = ScreenTool(d)
        _ = try await tool.run(look, ToolContext())
        await d.edit { $0.nodes[0].identifier = "b" }
        let result = try await tool.run(press, ToolContext())
        #expect(!result.final)
        #expect(await d.log.isEmpty)
    }

    @Test func sameWindowDifferentPage() async throws {
        let d = FakeDesktop(ScreenTests.page()), tool = ScreenTool(d)
        _ = try await tool.run(look, ToolContext())
        await d.edit { $0.url += "/checkout" }
        let result = try await tool.run(press, ToolContext())
        #expect(!result.final)
        #expect(await d.log.isEmpty)
    }

    @Test func switchAlreadyChanged() async throws {
        let d = FakeDesktop(EffectTests.window), tool = ScreenTool(d)
        _ = try await tool.run(look, ToolContext())
        await d.edit { $0.nodes[0].selected = true }
        let result = try await tool.run(press, ToolContext())
        #expect(!result.final)
        #expect(await d.log.isEmpty)
    }

    @Test func vanishedFieldDoesNotProveWrite() {
        let before = EffectTests.window
        var after = before
        after.nodes.remove(at: 2)
        #expect(!Effect.judge(.write(3,"abc", false), before.node(3), before: before, after: after).counts)
    }

    @Test func missingFirstFieldStopsBeforeSecond() async throws {
        let d = FakeDesktop(ScreenTests.page()), tool = ScreenTool(d)
        _ = try await tool.run(look, ToolContext())
        let out = try await tool.run(["action":"act","steps":[["do":"write","id":1,"text":"First"],["do":"write","id":4,"text":"Second"]],"last":true], ToolContext())
        #expect(!out.final)
        #expect(await d.log.count == 1)
    }

    @Test func waitFailureSkipsClick() async throws {
        let d = FakeDesktop(EffectTests.window), tool = ScreenTool(d)
        _ = try await tool.run(look, ToolContext())
        let out = try await tool.run(["action":"act","steps":[["do":"wait","text":"Never appears","seconds":1],["do":"press","id":1]],"last":true], ToolContext())
        #expect(!out.final)
        #expect(await d.log.isEmpty)
    }

    @Test func duplicateMenuIsAmbiguous() {
        let item = MenuCommand(path:["File","Open"])
        #expect(throws: SkyError.self) { try MenuCommand.find("File > Open", in: [item,item]) }
    }

    @Test func partialTreeDoesNotProveButton() {
        let before = EffectTests.window
        var after = before
        after.partial = true
        after.nodes = []
        #expect(!Effect.judge(.press(2), before.node(2), before: before, after: after).counts)
    }

    private actor Broken: Desktop {
        var tapped = false
        func front() -> FrontApp { FrontApp(name:"Test",pid:1) }
        func snapshot(_ app: FrontApp) throws -> UISnapshot {
            if tapped { throw SkyError("timeout", .timeout) }
            return EffectTests.window
        }
        func window(_ app: FrontApp) -> Int { 1 }
        func perform(_ step: ScreenTool.Step, on node: UINode?) -> Bool { tapped = true; return true }
    }
    @Test func lostWindowIsNotSuccess() async throws {
        let tool = ScreenTool(Broken())
        _ = try await tool.run(look, ToolContext())
        let out = try await tool.run(press, ToolContext())
        #expect(!out.final && out.stuck)
    }
}

extension PrecisionTests {
    @Test(arguments: [true,false]) func focusIsSerialized(opened: Bool) async throws {
        let order = Box<[String]>([])
        var mac = Probe(), screen = Probe()
        mac.name = "mac"
        mac.body = { _ in
            try await Task.sleep(for: .milliseconds(40))
            await order.change { $0.append("mac") }
            if !opened { throw SkyError("not opened", .invalid) }
            return .done("opened")
        }
        screen.name = "screen"
        screen.body = { _ in await order.change { $0.append("screen") }; return .done("seen") }
        let calls = call("mac", ["action":"open_app"]).calls + call("screen", ["action":"look"]).calls
        let m = ScriptedModel([Completion(calls:calls), Completion(text:"end")])
        _ = await Assistant(model:m, tools:[mac,screen]).run("Check window",app:FrontApp())
        #expect(await order.value == (opened ? ["mac","screen"] : ["mac"]))
    }

    @Test func switchCannotBeConfirmedByReplacement() {
        let before = EffectTests.window
        var after = before
        after.nodes[0].label = "Unrelated"
        after.nodes[0].selected = true
        #expect(!Effect.judge(.press(1), before.node(1), before:before, after:after).counts)
    }
}
