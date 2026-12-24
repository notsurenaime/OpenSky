// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import Foundation
import Testing
@testable import OpenSkyCore

@MainActor @Suite struct KeyMapTests {
    @Test(arguments: [("German", CGKeyCode(16), CGKeyCode(6)), ("US", 6, 16), ("French", 13, 16)]) func undoIsTheRightKeyEverywhere(_ l: (String, CGKeyCode, CGKeyCode)) throws {
        let m = try #require(KeyMap.named("com.apple.keylayout." + l.0))
        #expect(m.resolve("cmd+z")! == (l.1, .maskCommand) && m.resolve("cmd+y")! == (l.2, .maskCommand))
    }
    @Test func germanZoomAndBack() throws {
        let m = try #require(KeyMap.named("com.apple.keylayout.German"))
        #expect(m.resolve("cmd+plus")! == (30, .maskCommand) && m.resolve("cmd+minus")! == (44, .maskCommand) && m.resolve("cmd+0")! == (29, .maskCommand))
        #expect(m.resolve("cmd+[")! == (123, .maskCommand) && m.resolve("cmd+]")! == (124, .maskCommand))
        #expect(m.resolve("cmd+shift+z")! == (16, [.maskCommand, .maskShift]) && m.resolve("shift+tab")! == (48, .maskShift))
    }
    @Test func shiftIsAddedWhereACharacterNeedsIt() throws {
        let us = try #require(KeyMap.named("com.apple.keylayout.US")), fr = try #require(KeyMap.named("com.apple.keylayout.French"))
        #expect(us.resolve("cmd+plus")! == (24, [.maskCommand, .maskShift]) && us.resolve("cmd+[")! == (33, .maskCommand))
        #expect(fr.resolve("cmd+0")! == (29, [.maskCommand, .maskShift]))
    }
    @Test func theActiveLayoutKnowsEveryAllowedShortcut() throws {
        let m = try #require(KeyMap.current())
        for k in Guard.safeKeys { #expect(Input.normalize(k) == k && m.resolve(k) != nil, "\(k)") }
    }
}

@Suite struct EffectTests {
    static func box(_ y: Double, _ x: Double = 10) -> CGRect { CGRect(x: x, y: y, width: 100, height: 20) }
    static let window = UISnapshot(app: "Test", window: "Fenster", nodes: [
        UINode(id: 1, role: "checkbox", label: "Töne", frame: box(0), actions: ["press"]), UINode(id: 2, role: "button", label: "Laden", frame: box(40), actions: ["press"]),
        UINode(id: 3, role: "field", label: "Name", frame: box(80), actions: ["click"]), UINode(id: 4, role: "text", label: "12:00:01", frame: box(700, 900)),
        UINode(id: 5, role: "tab", label: "Zwei", frame: box(120), actions: ["press"]), UINode(id: 6, role: "row", label: "Zeile", frame: box(300), actions: ["click"])], place: 1)
    func after(_ f: (inout UISnapshot) -> Void) -> UISnapshot { var s = Self.window; f(&s); return s }
    func judge(_ s: ScreenTool.Step, _ a: UISnapshot, _ r: Set<String> = []) -> Effect { Effect.judge(s, s.target.flatMap(Self.window.node), before: Self.window, after: a, restless: r) }

    @Test func aClockProvesNothing() {
        let a = after { $0.nodes[3].label = "12:00:02" }
        #expect(!judge(.press(2), a).counts && !judge(.press(1), a).counts && !judge(.key("escape"), a).counts)
    }
    @Test func switchesHaveToFlip() {
        #expect(judge(.press(1), after { $0.nodes[0].selected = true }) == .confirmed)
        // Something else reacted, the switch did not.
        #expect(!judge(.press(1), after { $0.nodes[1].enabled = false }).counts)
        #expect(judge(.press(5), after { $0.nodes[4].selected = true }) == .confirmed)
    }
    @Test func fieldsHaveToHoldTheText() {
        #expect(judge(.write(3, "Anna  B", false), after { $0.nodes[2].value = "Anna B" }) == .confirmed)
        #expect(!judge(.write(3, "Anna", false), after { $0.nodes[2].value = "Ann" }).counts)
    }
    @Test func buttonsMayChangeWhatIsNearOrTheWindow() {
        #expect(judge(.press(2), after { $0.nodes.append(UINode(id: 9, role: "text", label: "Fertig", frame: Self.box(60))) }) == .changed)
        #expect(judge(.press(2), after { $0.place = 2 }) == .confirmed)
        #expect(!judge(.press(2), Self.window).counts)
    }
    @Test func scrollingHasADirection() {
        let up = after { for i in $0.nodes.indices { $0.nodes[i].frame.origin.y -= 50 } }
        #expect(judge(.scroll(6, -8), up) == .confirmed && !judge(.scroll(6, 8), up).counts && !judge(.scroll(6, -8), Self.window).counts)
    }
    @Test func aTickingWindowDoesNotFakeSuccess() async throws {
        let d = FakeDesktop(Self.window), t = ScreenTool(d)
        await d.watch { n, s in s.nodes[3].label = "12:00:\(10 + n)" }
        _ = try await t.run(["action": "look"], ToolContext())
        let r = try await t.run(["action": "act", "steps": [["do": "press", "id": 2]], "last": true], ToolContext())
        #expect(!r.final && r.text.hasPrefix("Sent, but not confirmed"))
    }
    @Test func everyFieldOfABatchIsChecked() async throws {
        // The second field pushes the first one's text out.
        let two = UISnapshot(app: "Test", nodes: [UINode(id: 1, role: "field", label: "Von", frame: Self.box(0)), UINode(id: 2, role: "field", label: "Bis", frame: Self.box(40))], place: 1)
        for good in [true, false] {
            let d = FakeDesktop(two) { step, s in if case .write(let i, let x, _) = step { s.nodes[i - 1].value = x; if !good, i == 2 { s.nodes[0].value = "" } } }, t = ScreenTool(d)
            _ = try await t.run(["action": "look"], ToolContext())
            let r = try await t.run(["action": "act", "steps": [["do": "write", "id": 1, "text": "Ulm"], ["do": "write", "id": 2, "text": "Bonn"]], "last": true], ToolContext())
            #expect(r.final == good, "\(r.text)")
        }
    }
    @Test func anotherWindowOfTheSameAppStopsTheStep() async throws {
        let d = FakeDesktop(Self.window), t = ScreenTool(d)
        _ = try await t.run(["action": "look"], ToolContext()); await d.edit { $0.place = 2 }
        for step in [["do": "press", "id": 2], ["do": "key", "key": "escape"]] as [JSON] {
            let r = try await t.run(["action": "act", "steps": [step]], ToolContext())
            #expect(r.text.hasPrefix("Step 1 not done, another window")); #expect(await d.log.isEmpty)
            await d.edit { $0.place = 1 }; _ = try await t.run(["action": "look"], ToolContext()); await d.edit { $0.place = 2 }
        }
        // Switched in the very last moment, while the pointer is flying.
        await d.edit { $0.place = 1 }; _ = try await t.run(["action": "look"], ToolContext())
        await #expect(throws: SkyError.self) { try await t.run(["action": "act", "steps": [["do": "press", "id": 2]]], ToolContext(point: { _, _, _ in await d.edit { $0.place = 2 } })) }
        #expect(await d.log.isEmpty)
    }
    @Test func aLineBreakInAFieldAsks() {
        #expect(Guard.keyboard([.write(3, "Hallo\nWelt", false)], in: Self.window) != nil && Guard.keyboard([.write(3, "Hallo", false)], in: Self.window) == nil)
    }
}

@Suite struct NumberTests {
    @Test func understandsNumbers() {
        for s in ["Zeig Nummern", "Zeig mir mal die Nummern bitte.", "Nummern einblenden", "Blende die Nummern ein", "show me the numbers"] { #expect(NumberCommand(s, visible: false) == .show, "\(s)") }
        for s in ["Nummern weg", "Blende die Nummern aus", "hide the numbers"] { #expect(NumberCommand(s, visible: true) == .hide, "\(s)") }
        for (s, n) in [("Klick 7", 7), ("Klick auf die sieben.", 7), ("Nummer siebenundzwanzig", 27), ("die zwölf bitte", 12), ("eins", 1), ("press twenty-seven", 27), ("48", 48)] { #expect(NumberCommand(s, visible: true) == .pick(n), "\(s)") }
    }
    @Test func leavesEverythingElseAlone() {
        for s in ["Klick 7", "sieben", "Zeig mir die Nummern von Anna", "Stell einen Timer auf zehn Minuten"] { #expect(NumberCommand(s, visible: false) == nil, "\(s)") }
        for s in ["Stell einen Timer auf zehn Minuten", "Was ist sieben mal acht", "Lautstärke auf 30", "Klick auf Speichern", "120"] { #expect(NumberCommand(s, visible: true) == nil, "\(s)") }
    }
    @Test func numbersFollowTheReadingOrderAndDoNotOverlap() {
        func n(_ i: Int, _ x: Double, _ y: Double, _ role: String = "button", secure: Bool = false, enabled: Bool = true) -> UINode { UINode(id: i, role: role, label: "K\(i)", frame: CGRect(x: x, y: y, width: 60, height: 20), actions: ["press"], enabled: enabled, secure: secure) }
        let s = UISnapshot(app: "A", nodes: [n(1, 200, 102), n(2, 10, 100), n(3, 12, 103), n(4, 10, 10), n(5, 400, 10, "field", secure: true), n(6, 500, 10, enabled: false), n(7, 11, 101, "row")])
        #expect(ScreenTool.worthNumbering(s).map(\.id) == [4, 2, 1])
        #expect(ScreenTool.worthNumbering(UISnapshot(app: "A", nodes: (0..<90).map { n($0, 10, Double($0) * 40) })).count == 48)
    }
}
