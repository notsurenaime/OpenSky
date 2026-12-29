// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import OpenSkyCore
import SwiftUI

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let engine = Engine()
    private(set) lazy var session = Session(engine: engine)
    private(set) lazy var capsule = CapsulePanel(session)
    let signals = Signals()
    private let workspaceKey = Hotkey(id:2)
    private var workspaceOrigin: NSRunningApplication?
    private var workspaceWindow: NSWindow?
    private var workspaceKeyActive = false
    private let hotkey = Hotkey()
    private var item: NSStatusItem?, window: NSWindow?, pressed = Date.distantPast, escapes: Any?, lastEscape = Date.distantPast, held = false
    var simulation: String?
    private var terminator: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.accessory)
        // Being told to stop from outside is a normal quit, so connected services end too.
        signal(SIGTERM, SIG_IGN)
        terminator = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        terminator?.setEventHandler { NSApp.terminate(nil) }; terminator?.resume()
        Trace.event("start", ["version": .string(OpenSky.version), "control": .bool(Permissions.control), "screen": .bool(Permissions.picture), "microphone": .bool(Permissions.microphone == .authorized)])
        buildMenu()
        capsule.onMenu = { [weak self] e, v in guard let self else { return }; NSMenu.popUpContextMenu(self.menu(), with: e, for: v) }
        capsule.refresh()
        hotkey.onPress = { [weak self] in self?.keyDown() }
        hotkey.onRelease = { [weak self] in self?.keyUp() }
        if !hotkey.register() { Trace.event("hotkey_taken") }
        workspaceKey.onPress = { [weak self] in self?.showWorkspace() }
        workspaceKeyActive = workspaceKey.register(Hotkey.work)
        signals.start(engine)
        let c = NSWorkspace.shared.notificationCenter
        c.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.woke() } }
        c.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.session.listener.stop() } }
        watchState()
        Task {
            await engine.start()
            if let simulation { session.listener.simulate(simulation, hints: Settings.current.wakeWords); return }
            if Permissions.microphone == .authorized { session.listenForWake() }
        }
        if simulation == nil, !UserDefaults.standard.bool(forKey: "setupDone") { openSettings(.setup) }
    }
    func applicationWillTerminate(_ n: Notification) { let e = engine, s = DispatchSemaphore(value: 0); Task.detached { await e.stop(); s.signal() }; _ = s.wait(timeout: .now() + 1.5) }
    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows f: Bool) -> Bool { openSettings(.general); return true }

    private func woke() { DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in guard let self else { return }; self.session.listenForWake(); Task { await self.engine.prime() } } }

    // MARK: Shortcut: tap to talk, hold to talk, double tap to type

    private func keyDown() {
        let now = Date()
        if now.timeIntervalSince(pressed) < 0.38, session.phase == .listening || session.phase == .idle { pressed = .distantPast; held = false; session.beginTyping(); return }
        pressed = now
        held = session.phase != .thinking && session.phase != .confirm
        session.toggle()
    }
    private func keyUp() { if held, Date().timeIntervalSince(pressed) > 0.45 { session.finishSpeaking() }; held = false }

    /// While OpenSky works, pressing Escape twice stops it. The monitor only exists during that time.
    private func watchState() {
        let busy = withObservationTracking { session.phase == .thinking || session.phase == .confirm || session.phase == .listening || session.speaking } onChange: { [weak self] in Task { @MainActor in self?.watchState() } }
        if busy, escapes == nil {
            escapes = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in
                guard e.keyCode == 53 else { return }
                MainActor.assumeIsolated { guard let self else { return }; if Date().timeIntervalSince(self.lastEscape) < 1 { self.session.cancel() }; self.lastEscape = Date() }
            }
        } else if !busy, let m = escapes { NSEvent.removeMonitor(m); escapes = nil }
        updateIcon()
    }
    private func updateIcon() {
        let muted = withObservationTracking { Settings.current.wakeEnabled && session.mic != .on && session.mic != .starting } onChange: { [weak self] in Task { @MainActor in self?.updateIcon() } }
        item?.button?.image = LogoShape.menuImage(muted: muted)
    }

    // MARK: Menu

    private func buildMenu() {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item?.button?.image = LogoShape.menuImage(muted: false); item?.button?.toolTip = "OpenSky"
        let m = NSMenu(); m.delegate = self; item?.menu = m
        // Standard editing shortcuts for the text fields.
        let main = NSMenu(), edit = NSMenuItem(), e = NSMenu(title: "Edit")
        for (t, a, k) in [("Undo", "undo:", "z"), ("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] { e.addItem(withTitle: t, action: Selector((a)), keyEquivalent: k) }
        e.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        edit.submenu = e; main.addItem(NSMenuItem()); main.addItem(edit); NSApp.mainMenu = main
    }
    func menuNeedsUpdate(_ m: NSMenu) { m.removeAllItems(); for i in menu().items { i.menu?.removeItem(i); m.addItem(i) } }
    private func menu() -> NSMenu {
        let m = NSMenu()
        func add(_ t: String, _ a: Selector, on: Bool? = nil, _ note: String = "") { let i = m.addItem(withTitle: t, action: a, keyEquivalent: ""); i.target = self; if let on { i.state = on ? .on : .off }; if !note.isEmpty { i.badge = NSMenuItemBadge(string: note) } }
        add(L("Sprechen", "Talk"), #selector(talk), Hotkey.combo.label)
        add(L("Tippen …", "Type …"), #selector(type))
        add(L("Arbeitsbereich …","Workspace …"),#selector(showWorkspace),workspaceKeyActive ? Hotkey.work.label : "")
        m.addItem(.separator())
        add(L("Auf Rufnamen hören", "Listen for the wake word"), #selector(toggleWake), on: Settings.current.wakeEnabled)
        add(L("Antworten vorlesen", "Speak replies"), #selector(toggleSpeech), on: Settings.current.speakReplies)
        add(L("Testmodus", "Test mode"), #selector(toggleTest), on: Trace.testing, Trace.testing ? L("schreibt mit", "writing down") : "")
        if Trace.testing { add(L("Fehler merken", "Note a mistake"), #selector(markMistake)) }
        add(L("Gespräch vergessen", "Forget conversation"), #selector(forget))
        m.addItem(.separator())
        add(L("Einstellungen …", "Settings …"), #selector(settings))
        add(L("OpenSky beenden", "Quit OpenSky"), #selector(quit))
        return m
    }
    @objc func showWorkspace() {
        if let w = workspaceWindow, w.isKeyWindow { w.close(); return }
        let front = NSWorkspace.shared.frontmostApplication
        if front?.processIdentifier != ProcessInfo.processInfo.processIdentifier { workspaceOrigin = front }
        if let w = workspaceWindow, w.isVisible {
            NSApp.activate()
            w.makeKeyAndOrderFront(nil)
            return
        }
        let app = FrontApp(name:front?.localizedName ?? "",bundle:front?.bundleIdentifier ?? "",pid:front?.processIdentifier ?? 0)
        if workspaceWindow == nil {
            let w = NSWindow(contentRect:NSRect(x:0,y:0,width:800,height:550),styleMask:[.titled,.closable,.resizable,.miniaturizable,.fullSizeContentView],backing:.buffered,defer:false)
            w.title = "Sky · Arbeitsbereich"; w.titlebarAppearsTransparent = true; w.titleVisibility = .hidden
            w.minSize = NSSize(width:695,height:455); w.center(); w.setFrameAutosaveName("workspace")
            w.isReleasedWhenClosed = false
            NotificationCenter.default.addObserver(forName:NSWindow.willCloseNotification,object:w,queue:.main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.workspaceWindow?.contentView = nil
                    let origin = self.workspaceOrigin
                    self.workspaceOrigin = nil
                    if NSApp.isActive, let origin, !origin.isTerminated {
                        NSApp.yieldActivation(to:origin)
                        origin.activate()
                    }
                }
            }
            workspaceWindow = w
        }
        workspaceWindow?.contentView = NSHostingView(rootView:WorkspaceView(engine:engine,signals:signals,front:app))
        NSApp.activate()
        workspaceWindow?.makeKeyAndOrderFront(nil)
    }
    @objc private func talk() { session.beginListening() }
    @objc private func type() { session.beginTyping() }
    @objc private func toggleWake() { Settings.update { $0.wakeEnabled.toggle() }; session.listenForWake() }
    @objc private func toggleSpeech() { Settings.update { $0.speakReplies.toggle() } }
    @objc private func toggleTest() { session.test(Trace.testing ? .stop : .start) }
    @objc private func markMistake() { session.test(.wrong("")) }
    @objc private func forget() { session.forget() }
    @objc private func settings() { openSettings(.general) }
    @objc private func quit() { NSApp.terminate(nil) }

    func openSettings(_ page: SettingsPage) {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 560), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = "OpenSky"; w.titlebarAppearsTransparent = true; w.titleVisibility = .hidden; w.isReleasedWhenClosed = false; w.center(); w.minSize = NSSize(width: 680, height: 480)
            w.setFrameAutosaveName("settings"); window = w
            // A closed page must not keep checking permissions in the background.
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.window?.contentView = nil } }
        }
        window?.contentView = NSHostingView(rootView: SettingsView(app: self, page: page))
        NSApp.activate(); window?.makeKeyAndOrderFront(nil)
    }
    func settingsWindow() -> NSWindow? { window }
    func hotkeyChanged() -> Bool { hotkey.register() }
}
