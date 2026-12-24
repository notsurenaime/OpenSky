// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import Foundation
import AppKit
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

/// Long work on the screen has to survive obstacles, and direct switches have to tell the truth.
@Suite struct LongControlTests {
    actor Switches: SystemSwitches {
        var on: [SystemTool.Item: Bool] = [.bluetooth: false, .wifi: true, .dark_mode: false], stuck = false, paired: [SystemTool.Device] = [], turned = 0
        func isOn(_ i: SystemTool.Item) -> Bool? { on[i] }
        func turn(_ i: SystemTool.Item, _ v: Bool) -> Bool { turned += 1; if !stuck { on[i] = v }; return true }
        func brightness() -> Int? { 50 }
        func setBrightness(_ p: Int) -> Bool { true }
        func devices() -> [SystemTool.Device] { paired }
        func connect(_ d: SystemTool.Device, _ v: Bool) -> Bool { true }
        func open(_ p: String) -> Bool { true }
        func jam() { stuck = true }
        func pair(_ d: [SystemTool.Device]) { paired = d }
    }
    @Test func switchesDirectly() async throws {
        let m = Switches(), t = SystemTool(m), x = ToolContext()
        let r = try await t.run(["action": "set", "item": "bluetooth", "on": true], x)
        #expect(r.final && r.summary.hasPrefix("Bluetooth")); #expect(await m.isOn(.bluetooth) == true)
        // Already on: nothing is touched, and that is fine.
        _ = try await t.run(["action": "set", "item": "bluetooth", "on": true], x)
        #expect(await m.turned == 1)
        await #expect(throws: SkyError.self) { try await t.run(["action": "set", "item": "night_shift", "on": true], x) }
    }
    @Test func neverClaimsASwitchThatDidNotMove() async {
        let m = Switches(); await m.jam()
        await #expect(throws: SkyError.self) { try await SystemTool(m).run(["action": "set", "item": "bluetooth", "on": true], ToolContext()) }
    }
    @Test func asksBeforeCuttingOffKeyboardOrInternet() async {
        let m = Switches(), t = SystemTool(m), off: JSON = ["action": "set", "item": "bluetooth", "on": false]
        #expect(await t.risk(off) == .routine)
        await m.pair([.init(name: "Magic Mouse", address: "1", connected: true, input: true)])
        #expect(await t.risk(off) != .routine)
        #expect(await t.risk(["action": "set", "item": "wifi", "on": false]) != .routine)
        #expect(await t.risk(["action": "set", "item": "bluetooth", "on": true]) == .routine)
    }
    @Test func openingIsOnlyEnoughWhenAsked() {
        func enough(_ s: String, _ n: String, _ a: JSON) -> Bool { Assistant.enough(ToolCall(id: "1", name: n, arguments: a.text), s, alone: true) }
        let settings: JSON = ["action": "open_app", "app": "Systemeinstellungen"]
        #expect(!enough("Mach mein Bluetooth an", "mac", settings))
        #expect(!enough("Schalte den Startton aus", "settings", ["action": "open", "page": "sound"]))
        #expect(!enough("Stell die Maus auf 8", "settings", ["action": "open", "page": "mouse"]))
        #expect(!enough("Öffne die Systemeinstellungen und mach Bluetooth an", "mac", settings))
        #expect(enough("Öffne die Systemeinstellungen", "mac", settings))
        #expect(enough("Mach YouTube auf", "mac", ["action": "open_url", "url": "https://www.youtube.com"]))
        #expect(enough("Such auf Amazon nach Kabeln", "mac", ["action": "open_url", "url": "https://www.amazon.de/s?k=kabel"]))
        #expect(enough("Safari bitte", "mac", ["action": "open_app", "app": "Safari"]))
        #expect(enough("Mach das Licht an", "home", ["action": "on"]))
    }
    @Test func settingsPagesAreFreeExceptTheSensitiveOnes() {
        func why(_ page: String, _ role: String, _ label: String) -> String? { Guard.reason(app: "Systemeinstellungen", window: page, targets: [UINode(id: 1, role: role, label: label, actions: ["press"])], keys: []) }
        #expect(why("Bluetooth", "switch", "Bluetooth") == nil && why("Schreibtisch & Dock", "switch", "Dock ausblenden") == nil && why("Ton", "row", "Datenschutz & Sicherheit") == nil)
        for p in ["Datenschutz & Sicherheit", "Touch ID & Passwort", "Benutzer:innen & Gruppen", "Bildschirm sperren", "Freigaben", ""] { #expect(why(p, "switch", "Zugriff") != nil, "\(p)") }
        #expect(Guard.reason(app: "Terminal", targets: [], keys: ["enter"]) != nil)
    }
    @Test func findsMenuCommands() throws {
        let all = [["Ablage", "Neue Notiz"], ["Ablage", "Exportieren als", "PDF …"], ["Bearbeiten", "Löschen"], ["Darstellung", "Löschen"]].map { MenuCommand(path: $0) }
        #expect(try MenuCommand.find("Ablage > Neue Notiz", in: all).title == "Neue Notiz")
        #expect(try MenuCommand.find("Exportieren als > PDF", in: all).path.count == 3)
        #expect(try MenuCommand.find("neue notiz", in: all).title == "Neue Notiz")
        #expect(throws: SkyError.self) { try MenuCommand.find("Löschen", in: all) }
        #expect(throws: SkyError.self) { try MenuCommand.find("Drucken", in: all) }
    }
    actor MenuDesk: Desktop {
        var chosen: [[String]] = [], app = FrontApp(name: "Notizen", pid: 3), dead = false
        func front() -> FrontApp { app }
        func snapshot(_ a: FrontApp) -> UISnapshot { UISnapshot(app: a.name, window: chosen.isEmpty ? "A" : "B", nodes: (1...6).map { UINode(id: $0, role: "button", label: "Knopf \($0)", frame: CGRect(x: 10, y: $0 * 30, width: 50, height: 20), actions: ["press"]) }, place: 1) }
        func window(_ a: FrontApp) -> Int { 1 }
        func menus(_ a: FrontApp) -> [MenuCommand] { [MenuCommand(path: ["Ablage", "Neue Notiz"]), MenuCommand(path: ["Ablage", "Alle löschen"])] }
        func perform(_ s: ScreenTool.Step, on n: UINode?) -> Bool { if case .menu(let p) = s { chosen.append(p); return true }; return !dead }
        func kill() { dead = true }
        func other() { app = FrontApp(name: "Kalender", pid: 9) }
    }
    @Test func menuStepsNeedNoLookAndStillAsk() async throws {
        let d = MenuDesk(), t = ScreenTool(d)
        _ = try await t.run(["action": "act", "steps": [["do": "menu", "text": "Ablage > Neue Notiz"]], "last": true], ToolContext())
        #expect(await d.chosen == [["Ablage", "Neue Notiz"]])
        await #expect(throws: SkyError.self) { try await t.run(["action": "act", "steps": [["do": "menu", "text": "Alle löschen"]]], ToolContext(confirm: { _ in false })) }
        #expect(await d.chosen.count == 1)
    }
    @Test func aDeadControlIsReportedNotFatal() async throws {
        let d = MenuDesk(), t = ScreenTool(d); await d.kill()
        _ = try await t.run(["action": "look"], ToolContext())
        let r = try await t.run(["action": "act", "steps": [["do": "press", "id": 1]], "last": true], ToolContext())
        #expect(!r.final && r.text.contains("another way"))
    }
    /// An app that pushes itself forward does not end the job. A person who clicks does.
    @Test func tellsAProgramFromAPerson() async throws {
        final class Hands: @unchecked Sendable { var n = 0 }
        let hands = Hands(), x = ToolContext(handsOn: { hands.n })
        for person in [false, true] {
            let d = MenuDesk(), t = ScreenTool(d)
            _ = try await t.run(["action": "look"], x)
            await d.other(); if person { hands.n += 1 }
            await #expect(throws: SkyError.self) { try await t.run(["action": "act", "steps": [["do": "press", "id": 1]]], x) }
        }
    }
    @Test func scrollsTheMainAreaWithoutAnID() {
        let side = (1...5).map { UINode(id: $0, role: "row", label: "s\($0)", frame: CGRect(x: 0, y: $0 * 30, width: 100, height: 20)) }, main = (6...10).map { UINode(id: $0, role: "switch", label: "m\($0)", frame: CGRect(x: 300, y: ($0 - 5) * 30, width: 300, height: 20)) }
        #expect((ScreenTool.middle(UISnapshot(app: "a", nodes: side + main)) ?? 0) > 5)
    }
    /// Reads a drawn window and finds the words where they are.
    @Test func readsTextFromAPicture() async throws {
        let c = CGContext(data: nil, width: 800, height: 400, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 800, height: 400))
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        ("Neues Spiel" as NSString).draw(at: NSPoint(x: 100, y: 320), withAttributes: [.font: NSFont.systemFont(ofSize: 36)])
        ("Optionen" as NSString).draw(at: NSPoint(x: 500, y: 40), withAttributes: [.font: NSFont.systemFont(ofSize: 36)])
        NSGraphicsContext.current = nil
        let n = await Sight.text(in: c.makeImage()!, frame: CGRect(x: 1000, y: 500, width: 400, height: 200))
        let a = try #require(n.first { $0.label == "Neues Spiel" }), b = try #require(n.first { $0.label == "Optionen" })
        #expect(abs(a.center.x - 1100) < 25 && abs(a.center.y - 530) < 15 && abs(b.center.x - 1290) < 25 && abs(b.center.y - 670) < 15)
    }
}
