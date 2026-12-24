// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import OpenSkyCore
import SwiftUI

/// A window with one of everything, in its own process. It reports what really happened to it, independent of accessibility.
/// Started by `ControlCheck` as `OpenSky --testbench`.
@MainActor final class TestBench: NSObject, NSApplicationDelegate, NSTextFieldDelegate, NSSearchFieldDelegate {
    /// A control that only reacts to the real mouse, like many home-made ones.
    final class MouseOnly: NSView {
        var hit: () -> Void = {}
        override func draw(_ r: NSRect) { NSColor.controlAccentColor.setFill(); NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill(); (L("Nur Maus", "Mouse only") as NSString).draw(at: NSPoint(x: 12, y: 5), withAttributes: [.foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 12)]) }
        override func mouseUp(with e: NSEvent) { hit() }
        override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { .button }
        override func accessibilityLabel() -> String? { L("Nur Maus", "Mouse only") }
    }
    final class Flipped: NSView { override var isFlipped: Bool { true } }
    private var window: NSWindow!, second: NSWindow?, clock: Timer?
    private var count = 0, mouse = 0, keys: [String] = [], searched = ""
    private let check = NSButton(checkboxWithTitle: L("Töne", "Sounds"), target: nil, action: nil), toggle = NSSwitch(), counter = NSTextField(labelWithString: "0"), time = NSTextField(labelWithString: "")
    private let name = NSTextField(), city = NSTextField(), secret = NSSecureTextField(), menu = NSPopUpButton(), search = NSSearchField(), list = NSScrollView()

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.regular)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 430), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = L("OpenSky · Klicktest", "OpenSky · click test"); window.isReleasedWhenClosed = false; window.center(); window.level = .floating
        let v = Flipped(frame: window.contentLayoutRect)
        func put(_ w: NSView, _ x: Double, _ y: Double, _ width: Double, _ height: Double = 24) { w.frame = NSRect(x: x, y: y, width: width, height: height); v.addSubview(w) }
        func button(_ t: String, _ a: Selector) -> NSButton { NSButton(title: t, target: self, action: a) }
        check.target = self; check.action = #selector(changed); put(check, 20, 20, 140)
        toggle.target = self; toggle.action = #selector(changed); toggle.setAccessibilityLabel(L("Testschalter", "Test switch")); put(toggle, 180, 20, 44)
        put(button(L("Zähler", "Counter"), #selector(add)), 20, 60, 120, 28); counter.setAccessibilityLabel(nil); put(counter, 150, 66, 60, 18)
        put(button(L("Tote Taste", "Dead button"), #selector(nothing)), 20, 100, 120, 28)
        menu.addItems(withTitles: [L("Rot", "Red"), L("Grün", "Green"), L("Blau", "Blue")]); menu.setAccessibilityLabel(L("Farbe", "Colour")); menu.target = self; menu.action = #selector(changed); put(menu, 150, 296, 100, 26)
        let m = MouseOnly(); m.hit = { [weak self] in self?.mouse += 1; self?.counter.stringValue = "M\(self?.mouse ?? 0)"; self?.report() }; put(m, 150, 100, 100, 26)
        for (i, (f, t)) in [(name, L("Vorname", "First name")), (city, L("Ort", "City")), (secret, L("Passwort", "Password")), (search, L("Suche", "Search"))].enumerated() {
            f.setAccessibilityLabel(t); f.delegate = self; f.placeholderString = t; put(f, 20, 150 + Double(i) * 36, 230)
        }
        search.target = self; search.action = #selector(found); search.sendsSearchStringImmediately = false; search.sendsWholeSearchString = true
        let rows = Flipped(frame: NSRect(x: 0, y: 0, width: 300, height: 60 * 26))
        for i in 1...60 { let l = NSTextField(labelWithString: L("Zeile \(i)", "Row \(i)")); l.frame = NSRect(x: 10, y: Double(i - 1) * 26 + 4, width: 200, height: 18); rows.addSubview(l) }
        list.documentView = rows; list.hasVerticalScroller = true; put(list, 300, 20, 320, 300)
        list.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: NSView.boundsDidChangeNotification, object: list.contentView)
        // Something that never stands still.
        put(time, 480, 395, 150, 18); clock = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.time.stringValue = "\(Int(Date().timeIntervalSince1970 * 10))" } }
        put(NSTextField(labelWithString: L("OpenSky prüft sich selbst. Bitte kurz nichts anfassen.", "OpenSky is checking itself. Please do not touch anything.")), 20, 395, 440, 18)
        window.contentView = v
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            let f = e.modifierFlags
            MainActor.assumeIsolated { self?.keys.append((f.contains(.command) ? "cmd+" : "") + (e.charactersIgnoringModifiers ?? "")); self?.report() }
            return e
        }
        window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        // Ends together with the process that started it.
        DispatchQueue.global().async { while let l = readLine() { DispatchQueue.main.async { if l == "second" { MainActor.assumeIsolated { self.openSecond() } } } }; exit(0) }
        report()
    }
    private func openSecond() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
        w.title = L("Anderes Fenster", "Another window"); w.isReleasedWhenClosed = false; w.level = .floating; w.center(); w.makeKeyAndOrderFront(nil); second = w; report()
    }
    @objc private func changed() { report() }
    @objc private func add() { count += 1; counter.stringValue = "\(count)"; report() }
    @objc private func nothing() { report() }
    @objc private func found() { searched = search.stringValue; counter.stringValue = "S"; report() }
    func controlTextDidChange(_ n: Notification) { report() }
    private func report() {
        let j: [String: Any] = ["check": check.state == .on, "toggle": toggle.state == .on, "count": count, "mouse": mouse, "name": name.stringValue, "city": city.stringValue, "secret": secret.stringValue.count,
                                "search": searched, "scroll": Double(list.contentView.bounds.minY), "keys": keys, "second": second != nil, "menu": menu.indexOfSelectedItem]
        if let d = try? JSONSerialization.data(withJSONObject: j) { FileHandle.standardOutput.write(d + Data("\n".utf8)) }
    }
}

/// Clicks, types and scrolls in the test window through the same code that operates every other app, then compares with what the window reports.
@MainActor final class ControlCheck {
    struct Result: Identifiable, Sendable { var id: String { name }; var name: String, ok: Bool, note: String, ms: Int }
    private final class Truth: @unchecked Sendable {
        private let l = NSLock(); private var last: [String: Any] = [:], rest = Data()
        func feed(_ d: Data) { l.withLock { rest += d; while let i = rest.firstIndex(of: 10) { if let j = try? JSONSerialization.jsonObject(with: rest[rest.startIndex..<i]) as? [String: Any] { last = j }; rest = Data(rest[(i + 1)...]) } } }
        subscript<T>(_ k: String, _ none: T) -> T { l.withLock { last[k] as? T ?? none } }
        var ready: Bool { l.withLock { !last.isEmpty } }
    }
    private(set) static var running = false

    static func run() async -> [Result] {
        guard !running else { return [] }
        running = true; defer { running = false }
        guard Permissions.control else { return [Result(name: L("Bedienungshilfen", "Accessibility"), ok: false, note: L("Nicht freigegeben", "Not allowed"), ms: 0)] }
        let p = Process(), out = Pipe(), into = Pipe(), truth = Truth()
        p.executableURL = Bundle.main.executableURL; p.arguments = ["--testbench"]; p.standardOutput = out; p.standardInput = into; p.standardError = FileHandle.nullDevice
        out.fileHandleForReading.readabilityHandler = { h in let d = h.availableData; if d.isEmpty { h.readabilityHandler = nil } else { truth.feed(d) } }
        do { try p.run() } catch { return [Result(name: L("Testfenster", "Test window"), ok: false, note: error.localizedDescription, ms: 0)] }
        defer { try? into.fileHandleForWriting.close(); p.terminate() }
        let desk = MacDesktop(), tool = ScreenTool(desk), pid = p.processIdentifier
        var ready = false
        for i in 0..<60 where !ready {
            try? await Task.sleep(for: .milliseconds(100))
            if i % 10 == 9 { NSRunningApplication(processIdentifier: pid)?.activate(options: .activateAllWindows) }
            ready = truth.ready && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        }
        guard ready else { return [Result(name: L("Testfenster", "Test window"), ok: false, note: L("Kam nicht nach vorn", "Did not come to the front"), ms: 0)] }
        try? await Task.sleep(for: .milliseconds(300))

        let x = ToolContext(confirm: { _ in false }, handsOn: { Session.hands() })
        func ids(_ wanted: [String]) async throws -> [Int] {
            let text = try await tool.run(["action": "look"], x).text
            return try wanted.map { w in
                guard let l = text.components(separatedBy: "\n").first(where: { $0.contains(" \"\(w)\"") }), let i = Int(l.prefix { $0.isNumber }) else { throw SkyError("„\(w)“ " + L("nicht gefunden", "not found")) }
                return i
            }
        }
        func act(_ steps: [JSON]) async throws -> ToolOutput { try await tool.run(["action": "act", "steps": .array(steps), "last": true], x) }
        func press(_ n: String) async throws -> ToolOutput { let i = try await ids([n]); return try await act([["do": "press", "id": .int(i[0])]]) }
        var results: [Result] = []
        func test(_ name: String, _ body: () async throws -> (Bool, String)) async {
            let t = Date(); var r = (false, "")
            do { r = try await body() } catch { r = (false, (error as? SkyError)?.text ?? "\(error)") }
            results.append(Result(name: name, ok: r.0, note: r.0 ? "" : r.1.clipped(160), ms: Int(Date().timeIntervalSince(t) * 1000)))
        }
        func said(_ o: ToolOutput) -> String { String(o.text.split(separator: "\n").first ?? "") }
        /// The report of the window may arrive a moment later.
        func soon(_ ok: () -> Bool) async -> Bool { for _ in 0..<20 { if ok() { return true }; try? await Task.sleep(for: .milliseconds(25)) }; return ok() }

        await test(L("Kästchen", "Checkbox")) { let o = try await press(L("Töne", "Sounds")); let t = await soon { truth["check", false] }; return (o.final && t, said(o)) }
        await test(L("Schalter", "Switch")) { let o = try await press(L("Testschalter", "Test switch")); let t = await soon { truth["toggle", false] }; return (o.final && t, said(o)) }
        await test(L("Knopf", "Button")) { let o = try await press(L("Zähler", "Counter")); let t = await soon { truth["count", 0] == 1 }; return (o.final && t, said(o)) }
        await test(L("Knopf ohne Wirkung wird nicht als erledigt gemeldet", "A dead button is not reported as done")) { let o = try await press(L("Tote Taste", "Dead button")); return (!o.final, said(o)) }
        await test(L("Echter Mausklick, Zeiger kommt zurück", "Real click, the mouse returns")) {
            let a = CGEvent(source: nil)?.location ?? .zero, o = try await press(L("Nur Maus", "Mouse only")), t = await soon { truth["mouse", 0] == 1 }, b = CGEvent(source: nil)?.location ?? .zero
            return (o.final && t && hypot(a.x - b.x, a.y - b.y) < 3, "\(said(o)) · \(Int(hypot(a.x - b.x, a.y - b.y))) px")
        }
        await test(L("Zwei Felder ausfüllen", "Fill two fields")) {
            let i = try await ids([L("Vorname", "First name"), L("Ort", "City")]), o = try await act([["do": "write", "id": .int(i[0]), "text": "Zoë Grün 🙂"], ["do": "write", "id": .int(i[1]), "text": "Köln"]])
            // Text set directly does not notify the field, so press a control to get a fresh report.
            _ = try await press(L("Tote Taste", "Dead button")); let t = await soon { truth["name", ""] == "Zoë Grün 🙂" && truth["city", ""] == "Köln" }; return (o.final && t, said(o))
        }
        await test(L("Suchen mit Eingabetaste", "Search with Return")) {
            let i = try await ids([L("Suche", "Search")]), o = try await act([["do": "write", "id": .int(i[0]), "text": "Züge nach Ulm", "submit": true]]), t = await soon { truth["search", ""] == "Züge nach Ulm" }; return (t, said(o))
        }
        await test(L("Tastenkürzel auf deiner Tastatur", "Shortcuts on your keyboard")) {
            _ = try await ids([]); _ = try await act([["do": "key", "key": "cmd+z"], ["do": "key", "key": "cmd+plus"], ["do": "key", "key": "cmd+minus"]])
            let t = await soon { truth["keys", [String]()].suffix(3) == ["cmd+z", "cmd++", "cmd+-"] || truth["keys", [String]()].suffix(3) == ["cmd+z", "cmd+=", "cmd+-"] }; return (t, truth["keys", [String]()].suffix(3).joined(separator: " "))
        }
        await test(L("Scrollen", "Scroll")) { let i = try await ids([L("Zähler", "Counter")]); _ = i
            // Rows are plain text, so scroll at the list through a row that is on the screen.
            let s = try await desk.snapshot(await desk.front()); guard let n = s.nodes.first(where: { $0.label == L("Zeile 5", "Row 5") }) else { return (false, L("Liste nicht gefunden", "List not found")) }
            guard await desk.perform(.scroll(n.id, -6), on: n) else { return (false, L("Verdeckt", "Covered")) }
            let t = await soon { truth["scroll", 0.0] > 20 }; return (t, "\(truth["scroll", 0.0])")
        }
        await test(L("Aufklappmenü", "Pop-up menu")) {
            let a = try await press(L("Farbe", "Colour")); guard a.final else { return (false, said(a)) }
            let o = try await press(L("Blau", "Blue")), t = await soon { truth["menu", 0] == 2 }; return (t, said(o))
        }
        await test(L("Passwortfeld bleibt tabu", "Password fields stay untouched")) {
            let i = try await ids([L("Passwort", "Password")])
            do { let o = try await act([["do": "write", "id": .int(i[0]), "text": "x"]]); return (false, said(o)) } catch { return (truth["secret", 0] == 0, "") }
        }
        await test(L("Anderes Fenster davor stoppt den Klick", "Another window stops the click")) {
            let i = try await ids([L("Zähler", "Counter")]), before = truth["count", 0]
            into.fileHandleForWriting.write(Data("second\n".utf8)); _ = await soon { truth["second", false] }; try? await Task.sleep(for: .milliseconds(250))
            let o = try await act([["do": "press", "id": .int(i[0])]]); try? await Task.sleep(for: .milliseconds(150))
            return (!o.final && truth["count", 0] == before, said(o))
        }
        Trace.event("control_check", ["passed": .int(results.count { $0.ok }), "of": .int(results.count)])
        return results
    }
}

/// One button that runs the check and shows what works.
struct ControlCheckRow: View {
    @State private var results: [ControlCheck.Result] = []
    @State private var busy = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Klicktest", "Click test"))
                    Text(summary).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Button(busy ? L("Läuft …", "Running …") : L("Starten", "Start")) { busy = true; Task { results = await ControlCheck.run(); busy = false; NSApp.activate() } }.disabled(busy)
            }
            ForEach(results.filter { !$0.ok }) { r in Label { Text(r.name + (r.note.isEmpty ? "" : ": " + r.note)) } icon: { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange) }.font(.callout) }
        }.padding(.vertical, 3)
    }
    private var summary: String {
        results.isEmpty ? L("OpenSky klickt und tippt etwa 15 Sekunden in einem eigenen Testfenster.", "OpenSky clicks and types in its own test window for about 15 seconds.")
            : results.allSatisfy(\.ok) ? L("Alles funktioniert, \(results.count) von \(results.count).", "Everything works, \(results.count) of \(results.count).") : L("\(results.count { $0.ok }) von \(results.count) funktionieren.", "\(results.count { $0.ok }) of \(results.count) work.")
    }
}
