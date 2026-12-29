// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import AVFoundation
import Combine
import EventKit
import OpenSkyCore
import ServiceManagement
import SwiftUI

enum Permissions {
    static var microphone: AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .audio) }
    static var control: Bool { AXIsProcessTrusted() }
    static var picture: Bool { CGPreflightScreenCaptureAccess() }
    static func askPicture() { if !CGRequestScreenCaptureAccess() { open("ScreenCapture") } }
    /// The old entry of an earlier signature was removed. From now on only the switch in System Settings is missing.
    static var waitingForSwitch: Bool { !control && UserDefaults.standard.string(forKey: "controlAsked") == signature }
    /// What macOS ties the permission to. It only changes when OpenSky is signed differently.
    private static let signature: String = {
        var code: SecStaticCode?, rule: SecRequirement?, text: CFString?
        guard SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopyDesignatedRequirement(code, [], &rule) == errSecSuccess, let rule, SecRequirementCopyString(rule, [], &text) == errSecSuccess else { return "unknown" }
        return text as String? ?? "unknown"
    }()
    /// macOS keeps showing the entry of an earlier signature as allowed although it no longer counts. Removing OpenSky's own
    /// entry makes the system ask again. That happens once per signature, later clicks only open the list.
    static func askControl() {
        guard !control else { return }
        if waitingForSwitch { open("Accessibility"); return }
        Task { @MainActor in
            if let id = Bundle.main.bundleIdentifier {
                await Task.detached {
                    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil"); p.arguments = ["reset", "Accessibility", id]
                    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
                    if (try? p.run()) != nil { p.waitUntilExit() }
                }.value
            }
            UserDefaults.standard.set(signature, forKey: "controlAsked")
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        }
    }
    static func open(_ pane: String) { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(pane)")!) }
}

enum SettingsPage: String, CaseIterable, Identifiable {
    case setup, general, voice, connections, model, about
    var id: String { rawValue }
    var title: String {
        switch self {
        case .setup: L("Einrichtung", "Setup"); case .general: L("Allgemein", "General"); case .voice: L("Sprache", "Voice")
        case .connections: L("Verbindungen", "Connections"); case .model: L("Modell und Kosten", "Model and cost"); case .about: L("Datenschutz und Info", "Privacy and about")
        }
    }
    var icon: String { switch self { case .setup: "sparkles"; case .general: "gearshape"; case .voice: "mic"; case .connections: "point.3.connected.trianglepath.dotted"; case .model: "gauge.with.dots.needle.33percent"; case .about: "hand.raised" } }
}

struct SettingsView: View {
    let app: AppDelegate
    @State var page: SettingsPage
    @State private var file = Settings.current
    var body: some View {
        NavigationSplitView {
            List(SettingsPage.allCases, selection: Binding(get: { page }, set: { page = $0 ?? page })) { p in Label(p.title, systemImage: p.icon).tag(p) }
                .navigationSplitViewColumnWidth(200)
        } detail: {
            Group {
                switch page {
                case .setup: SetupPage(app: app, file: $file, go: { page = $0 })
                case .general: GeneralPage(app: app, file: $file)
                case .voice: VoicePage(app: app, file: $file)
                case .connections: ConnectionsPage(app: app, file: $file)
                case .model: ModelPage(app: app, file: $file)
                case .about: AboutPage(app: app, file: $file)
                }
            }.navigationTitle(page.title)
        }
        .onChange(of: file) { old, new in
            guard new != Settings.current else { return }
            Settings.update { current in
                // The separate workspace can change these while Settings is open.
                var next = new
                next.lifeEnabled = current.lifeEnabled; next.saveJobs = current.saveJobs
                next.notifyJobs = current.notifyJobs; next.notifyMeetings = current.notifyMeetings; next.notifyBudget = current.notifyBudget
                current = next
            }
            if old.wakeEnabled != new.wakeEnabled || old.wakeWords != new.wakeWords || old.microphone != new.microphone || old.language != new.language { app.session.listenForWake() }
            if old.servers != new.servers { Task { await app.engine.connections.configure(new.servers) } }
            app.capsule.refresh()
        }
    }
}

enum Light { case good, wait, off, bad }

/// One line with a state light, a short explanation and at most one button.
private struct StatusRow<Trailing: View>: View {
    var title: String, detail: String, light: Light
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: light == .good ? "checkmark.circle.fill" : light == .bad ? "exclamationmark.circle.fill" : light == .wait ? "circle.dotted" : "circle")
                .foregroundStyle(light == .good ? Color.green : light == .bad ? Color.orange : Color.secondary).font(.system(size: 17)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) { Text(title); if !detail.isEmpty { Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) } }
            Spacer(minLength: 12); trailing
        }.padding(.vertical, 3)
    }
}

private struct SetupPage: View {
    let app: AppDelegate
    @Binding var file: SettingsFile
    var go: (SettingsPage) -> Void
    @State private var tick = 0
    @State private var key = ""
    @State private var hasKey = false
    @State private var home: HomeAssistant.State = .signedOut
    private let clock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    var body: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    Image(nsImage: AppIcon.image).resizable().frame(width: 72, height: 72)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L("Willkommen bei OpenSky", "Welcome to OpenSky")).font(.title2.weight(.semibold))
                        Text(L("Sag \(file.wakeWords.prefix(2).map { "„\($0)“" }.joined(separator: ", ")) oder drück \(Hotkey.combo.label). Den Rest erledigst du im Gespräch.", "Say \(file.wakeWords.prefix(2).map { "“\($0)”" }.joined(separator: ", ")) or press \(Hotkey.combo.label). Everything else happens in conversation.")).foregroundStyle(.secondary)
                    }
                }.padding(.vertical, 6)
            }
            Section(L("Nötig", "Required")) {
                StatusRow(title: L("Sprachmodell", "Language model"), detail: hasKey ? L("Der Schlüssel liegt im Schlüsselbund.", "The key is in your keychain.") : L("OpenSky plant über OpenRouter. Trag deinen Schlüssel ein; er bleibt im Schlüsselbund.", "OpenSky plans through OpenRouter. Enter your key; it stays in the keychain."), light: hasKey ? .good : .off) {
                    if !hasKey { KeyField(key: $key) { save() } }
                }
                let mic = Permissions.microphone, trouble = Session.trouble(app.session.mic)
                StatusRow(title: L("Mikrofon", "Microphone"), detail: mic == .authorized && trouble != nil ? trouble! : L("Die Sprache wird auf diesem Mac erkannt. Es werden keine Aufnahmen gespeichert.", "Speech is recognised on this Mac. No recordings are kept."), light: mic == .authorized ? (trouble == nil ? .good : .bad) : mic == .denied ? .bad : .off) {
                    if mic == .notDetermined { Button(L("Erlauben", "Allow")) { app.session.listenForWake() } }
                    else if mic != .authorized { Button(L("Systemeinstellungen", "System Settings")) { Permissions.open("Microphone") } }
                }
            }
            Section(L("Empfohlen", "Recommended")) {
                StatusRow(title: L("Apps bedienen", "Control apps"), detail: Permissions.waitingForSwitch ? L("Fast fertig: Schalte OpenSky in der Liste „Gerätesteuerung und Datenzugriff“ ein. Neue Einträge stehen dort immer auf „aus“.", "Almost done: switch OpenSky on in the Accessibility list. New entries always start switched off.") : L("Mit „Bedienungshilfen“ kann OpenSky Tasten und Felder in Apps benutzen. Senden, Löschen und Kaufen fragt es immer nach.", "With Accessibility, OpenSky can use buttons and fields in apps. It always asks before sending, deleting or buying."), light: Permissions.control ? .good : .off) {
                    if !Permissions.control { Button(Permissions.waitingForSwitch ? L("Liste öffnen", "Open list") : L("Erlauben", "Allow")) { Permissions.askControl() } }
                }
                if Permissions.control { ControlCheckRow() }
                StatusRow(title: L("Bildschirm sehen", "See the screen"), detail: L("Für Screenshots und Fragen wie „Was siehst du?“. Nur wenn ein Auftrag es braucht, geht ein Bild an dein Sprachmodell. Nach dem Erlauben OpenSky neu starten.", "For screenshots and questions like “What do you see?”. A picture goes to your language model only when a request needs it. Restart OpenSky after allowing it."), light: Permissions.picture ? .good : .off) {
                    if !Permissions.picture { Button(L("Erlauben", "Allow")) { Permissions.askPicture() } }
                }
                StatusRow(title: "Home Assistant", detail: home == .ready ? L("Direkt verbunden", "Connected directly") : L("Licht, Steckdosen und Szenen ohne Umweg steuern", "Control lights, switches and scenes directly"), light: home == .ready ? .good : .off) {
                    if home != .ready { Button(L("Verbinden", "Connect")) { go(.connections) } }
                }
                StatusRow(title: L("Weitere Dienste", "More services"), detail: file.servers.isEmpty ? L("Musik, Video und alles, was MCP spricht", "Music, video and anything that speaks MCP") : L("\(file.servers.count) eingerichtet", "\(file.servers.count) configured"), light: file.servers.isEmpty ? .off : .good) {
                    Button(L("Ansehen", "View")) { go(.connections) }
                }
            }
            Section {
                HStack { Spacer(); Button(L("Fertig", "Done")) { UserDefaults.standard.set(true, forKey: "setupDone"); app.settingsWindow()?.close() }.buttonStyle(.borderedProminent).disabled(!hasKey || Permissions.microphone != .authorized) }
            }
        }.formStyle(.grouped)
        .id(tick / 1_000_000).onReceive(clock) { _ in tick += 1; Task { await look() } }.task { await look() }
    }
    private func look() async { let e = app.engine; hasKey = await Task.detached { e.hasKey }.value; home = await e.home.state }
    private func save() { try? Secrets.write(key.trimmingCharacters(in: .whitespacesAndNewlines), Secrets.openRouter); key = ""; app.engine.keyChanged(); Task { await look() } }
}
private struct KeyField: View {
    @Binding var key: String
    var save: () -> Void
    var body: some View { HStack { SecureField("sk-or-…", text: $key).labelsHidden().frame(width: 170).textFieldStyle(.roundedBorder).onSubmit(save); Button(L("Sichern", "Save"), action: save).fixedSize().disabled(key.count < 12) } }
}

private struct GeneralPage: View {
    let app: AppDelegate
    @Binding var file: SettingsFile
    @State private var login = SMAppService.mainApp.status == .enabled
    @State private var recording = false
    @State private var combo = Hotkey.combo.label
    @State private var note = ""
    @State private var monitor: Any?
    var body: some View {
        Form {
            Section {
                Picker(L("Sprache", "Language"), selection: $file.language) { Text("Deutsch").tag(Language.german); Text("English").tag(Language.english) }
                Toggle(L("Beim Anmelden öffnen", "Open at login"), isOn: $login).onChange(of: login) { _, on in
                    do { on ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister(); note = "" } catch { note = error.localizedDescription; login = SMAppService.mainApp.status == .enabled }
                }
                Toggle(L("Logo im Ruhezustand zeigen", "Show the logo when idle"), isOn: $file.showWhenIdle)
                LabeledContent(L("Position", "Position")) { Button(L("Zurücksetzen", "Reset")) { app.capsule.resetSpot() } }
            } footer: { Text(note.isEmpty ? L("Zieh das Logo an eine andere Stelle, wenn es dort besser passt.", "Drag the logo wherever it fits best.") : note).foregroundStyle(.secondary) }
            Section {
                LabeledContent(L("Kurzbefehl", "Shortcut")) { Button(recording ? L("Tasten drücken …", "Press keys …") : combo) { record() } }
            } footer: { Text(L("Einmal drücken: sprechen. Gedrückt halten: sprechen, bis du loslässt. Zweimal drücken: tippen. Zweimal Esc: anhalten.", "Press once to talk. Hold to talk until you let go. Press twice to type. Press Esc twice to stop.")).foregroundStyle(.secondary) }
            Section(L("Eigene Vorgaben", "Your instructions")) {
                TextEditor(text: $file.instructions).font(.body).frame(minHeight: 84).scrollContentBackground(.hidden)
                    .overlay(alignment: .topLeading) { if file.instructions.isEmpty { Text(L("Zum Beispiel: Antworte knapp. „Leselicht“ meint die Stehlampe.", "For example: Keep answers short. “Reading light” means the floor lamp.")).foregroundStyle(.tertiary).padding(.leading, 5).allowsHitTesting(false) } }
            }
        }.formStyle(.grouped)
    }
    private func record() {
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            defer { recording = false; if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil }
            guard e.keyCode != 53, let c = Hotkey.combo(from: e) else { return nil }
            let old = Hotkey.combo; Hotkey.combo = c
            if app.hotkeyChanged() { combo = c.label; note = "" } else { Hotkey.combo = old; _ = app.hotkeyChanged(); note = L("Dieser Kurzbefehl ist schon vergeben.", "That shortcut is already taken.") }
            return nil
        }
    }
}

private struct VoicePage: View {
    let app: AppDelegate
    @Binding var file: SettingsFile
    @State private var own = ""
    @State private var devices = Microphones.all
    var body: some View {
        Form {
            Section {
                Toggle(L("Auf Rufnamen hören", "Listen for the wake word"), isOn: $file.wakeEnabled)
                ForEach(Array(Set(WakeWord.choices + file.wakeWords)).sorted(), id: \.self) { w in
                    Toggle(w, isOn: Binding(get: { file.wakeWords.contains(w) }, set: { on in
                        if on { file.wakeWords.append(w) } else if file.wakeWords.count > 1 { file.wakeWords.removeAll { $0 == w } } })).disabled(!file.wakeEnabled)
                }
                HStack { TextField(L("Eigener Rufname", "Custom wake word"), text: $own).onSubmit(add); Button(L("Hinzufügen", "Add"), action: add).disabled(own.count < 4) }
            } footer: { Text(L("Der Rufname zählt nur am Satzanfang. Stille wird gar nicht erst ausgewertet, das spart Strom.", "The wake word only counts at the start of a sentence. Silence is not analysed at all, which saves power.")).foregroundStyle(.secondary) }
            Section {
                Toggle(L("Lange Gespräche", "Long conversations"), isOn: $file.continuous)
            } footer: { Text(L("Nach jeder Antwort kannst du 20 Sekunden ohne Rufnamen weitersprechen, mit dieser Option 90 Sekunden. Ein Modell auf diesem Mac prüft vorher, ob du OpenSky meinst.", "After each reply you can continue without the wake word for 20 seconds, or 90 with this option. A model on this Mac first checks whether you mean OpenSky.")).foregroundStyle(.secondary) }
            Section {
                Toggle(L("Antworten vorlesen", "Speak replies"), isOn: $file.speakReplies)
                Picker(L("Mikrofon", "Microphone"), selection: $file.microphone) { Text(L("Automatisch", "Automatic")).tag(""); ForEach(devices) { Text($0.name).tag($0.id) } }
            } footer: { Text(L("Automatisch nimmt bei Bluetooth-Kopfhörern das eingebaute Mikrofon. So behält deine Musik die volle Qualität.", "With Bluetooth headphones, automatic uses the built-in microphone, so your music keeps full quality.")).foregroundStyle(.secondary) }
        }.formStyle(.grouped)
    }
    private func add() { let w = own.trimmingCharacters(in: .whitespacesAndNewlines); guard w.count >= 4, !file.wakeWords.contains(w) else { return }; file.wakeWords.append(w); own = "" }
}

private struct ConnectionsPage: View {
    let app: AppDelegate
    @Binding var file: SettingsFile
    @State private var home: HomeAssistant.State = .signedOut
    @State private var health: [Connections.Health] = []
    @State private var devices = 0
    @State private var address = ""
    @State private var token = ""
    @State private var showToken = false
    @State private var busy = false
    @State private var note = ""
    @State private var found: [Importer.Found]?
    @State private var adding = false
    @State private var new = ServerConfig(id: "")
    @State private var argline = ""
    var body: some View {
        Form {
            Section("Home Assistant") {
                StatusRow(title: stateTitle, detail: devices > 0 && home == .ready ? L("\(devices) Geräte, live", "\(devices) devices, live") : note, light: home == .ready ? .good : home == .connecting ? .wait : file.homeAssistantURL.isEmpty ? .off : .bad) {
                    if home == .ready { Button(L("Abmelden", "Sign out")) { Task { await HomeAuth.shared.signOut(); await app.engine.home.stop(); await look() } } }
                }
                if home != .ready {
                    TextField(L("Adresse", "Address"), text: $address, prompt: Text(verbatim: "https://homeassistant.local:8123"))
                    if showToken { SecureField(L("Langlebiges Token", "Long-lived token"), text: $token) }
                    HStack {
                        Button(showToken ? L("Token sichern", "Save token") : L("Im Browser anmelden", "Sign in with browser")) { connect() }.buttonStyle(.borderedProminent).disabled(address.isEmpty || busy || (showToken && token.isEmpty))
                        if busy { ProgressView().controlSize(.small) }
                        Spacer(); Button(showToken ? L("Im Browser anmelden", "Use browser") : L("Token verwenden", "Use a token")) { showToken.toggle() }.buttonStyle(.link)
                    }
                }
            }
            Section {
                TextField(L("SearXNG-Adresse", "SearXNG address"), text: $file.searchURL, prompt: Text(verbatim: "https://search.example.org/search"))
            } header: { Text(L("Websuche", "Web search")) } footer: { Text(L("Sucht über deine eigene SearXNG-Instanz. Ohne Adresse bleibt die Websuche aus.", "Searches through your own SearXNG instance. Without an address, web search stays off.")).foregroundStyle(.secondary) }
            Section(L("Dienste über MCP", "Services over MCP")) {
                if health.isEmpty { Text(L("Noch keine Dienste", "No services yet")).foregroundStyle(.secondary) }
                ForEach(health) { h in serviceRow(h) }
                HStack { Button(L("Hinzufügen …", "Add …")) { new = ServerConfig(id: ""); argline = ""; adding = true }; Button(L("Aus Codex und Claude übernehmen …", "Import from Codex and Claude …")) { found = Importer.scan().filter { f in !file.servers.contains { $0.id == f.id } } } }
            }
        }.formStyle(.grouped)
        .task { address = file.homeAssistantURL; while !Task.isCancelled { await look(); try? await Task.sleep(for: .seconds(1.5)) } }
        .sheet(isPresented: $adding) { addSheet }
        .sheet(isPresented: Binding(get: { found != nil }, set: { if !$0 { found = nil } })) { ImportSheet(found: found ?? []) { chosen in
            for f in chosen { do { file.servers.append(try Importer.adopt(f)) } catch { note = error.localizedDescription } }; found = nil } }
    }
    private func light(_ h: Connections.Health) -> Light {
        if !h.enabled { return .off }
        switch h.state { case .failed: return .bad; case .connecting: return .wait; default: return .good }
    }
    private func failed(_ h: Connections.Health) -> Bool { if case .failed = h.state { return h.enabled }; return false }
    private func serviceRow(_ h: Connections.Health) -> some View {
        StatusRow(title: h.title, detail: describe(h), light: light(h)) {
            if failed(h) { Button(L("Erneut", "Retry")) { Task { try? await app.engine.connections.reconnect(h.id); await look() } } }
            Menu {
                Picker(L("Aufgabe", "Role"), selection: role(h.id)) { Text(L("Allgemein", "General")).tag(""); Text(L("Musik", "Music")).tag("music"); Text("Video").tag("video") }
                Button(L("Entfernen", "Remove"), role: .destructive) { remove(h.id) }
            } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 24)
            Toggle(h.title, isOn: enabled(h.id)).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }
    private var stateTitle: String { switch home { case .ready: L("Verbunden", "Connected"); case .connecting: L("Verbinde …", "Connecting …"); case .offline(let t): t; case .signedOut: L("Nicht angemeldet", "Not signed in") } }
    private func describe(_ h: Connections.Health) -> String {
        if !h.enabled { return L("Aus", "Off") }
        if case .failed(let t) = h.state { return t }
        return [h.role == "music" ? L("Musik", "Music") : h.role == "video" ? "Video" : nil, L("\(h.tools) Funktionen", "\(h.tools) functions")].compactMap { $0 }.joined(separator: " · ")
    }
    private func look() async { home = await app.engine.home.state; devices = await app.engine.home.entities().filter { HomeAssistant.controllable.contains($0.domain) }.count; health = await app.engine.connections.health() }
    private func connect() {
        guard let u = HomeAssistant.normalize(address) else { note = L("Diese Adresse ist ungültig.", "That address is not valid."); return }
        busy = true; note = ""
        Task {
            defer { busy = false }
            do {
                if showToken { try await HomeAuth.shared.use(token: token.trimmingCharacters(in: .whitespacesAndNewlines), for: u); token = "" }
                else { try await HomeAuth.shared.signIn(u) { link in DispatchQueue.main.async { NSWorkspace.shared.open(link) } } }
                file.homeAssistantURL = u.absoluteString
                await app.engine.home.start(u.absoluteString); try await app.engine.home.waitUntilReady(8)
                NSApp.activate(); app.session.listenForWake()
            } catch { note = error.localizedDescription }
            await look()
        }
    }
    private func index(_ id: String) -> Int? { file.servers.firstIndex { $0.id == id } }
    private func enabled(_ id: String) -> Binding<Bool> { Binding(get: { index(id).map { file.servers[$0].isEnabled } ?? false }, set: { v in if let i = index(id) { file.servers[i].enabled = v } }) }
    private func role(_ id: String) -> Binding<String> { Binding(get: { index(id).flatMap { file.servers[$0].role } ?? "" }, set: { v in if let i = index(id) { file.servers[i].role = v.isEmpty ? nil : v } }) }
    private func remove(_ id: String) { if let i = index(id) { for s in [file.servers[i].headersSecret, file.servers[i].envSecret].compactMap({ $0 }) { Secrets.delete(s) }; file.servers.remove(at: i) } }
    private var addSheet: some View {
        VStack(spacing: 0) {
            Form {
                TextField(L("Name", "Name"), text: Binding(get: { new.title ?? "" }, set: { new.title = $0; new.id = String($0.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }) }))
                TextField(L("Webadresse", "Web address"), text: Binding(get: { new.url ?? "" }, set: { new.url = $0.isEmpty ? nil : $0 }), prompt: Text(verbatim: "https://…/mcp"))
                TextField(L("oder Programm", "or program"), text: Binding(get: { new.command ?? "" }, set: { new.command = $0.isEmpty ? nil : $0 }), prompt: Text(verbatim: "/usr/bin/python3"))
                TextField(L("Argumente", "Arguments"), text: $argline)
            }.formStyle(.grouped)
            HStack { Spacer(); Button(L("Abbrechen", "Cancel")) { adding = false }.keyboardShortcut(.cancelAction)
                Button(L("Hinzufügen", "Add")) { if !argline.isEmpty { new.args = argline.components(separatedBy: " ").filter { !$0.isEmpty } }; file.servers.append(new); adding = false }
                    .keyboardShortcut(.defaultAction).disabled(new.id.isEmpty || (new.url == nil) == (new.command == nil) || index(new.id) != nil) }.padding()
        }.frame(width: 460, height: 300)
    }
}
private struct ImportSheet: View {
    let found: [Importer.Found]
    var done: ([Importer.Found]) -> Void
    @State private var on: Set<String> = []
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) { Text(L("Dienste übernehmen", "Import services")).font(.headline); Text(L("OpenSky startet diese Dienste dann selbst. Zugangsdaten wandern in den Schlüsselbund.", "OpenSky will then start these services itself. Credentials go to the keychain.")).font(.callout).foregroundStyle(.secondary) }.padding([.horizontal, .top], 20)
            Form { if found.isEmpty { Text(L("Nichts Neues gefunden", "Nothing new found")).foregroundStyle(.secondary) }
                ForEach(found) { f in Toggle(isOn: Binding(get: { on.contains(f.id) }, set: { if $0 { on.insert(f.id) } else { on.remove(f.id) } })) {
                    VStack(alignment: .leading, spacing: 2) { Text(f.config.name); Text("\(f.origin) · " + (f.config.url.flatMap { URL(string: $0)?.host() } ?? (f.config.command as NSString?)?.lastPathComponent ?? "")).font(.caption).foregroundStyle(.secondary) } } } }.formStyle(.grouped)
            HStack { Spacer(); Button(L("Abbrechen", "Cancel")) { done([]) }.keyboardShortcut(.cancelAction); Button(L("Übernehmen", "Import")) { done(found.filter { on.contains($0.id) }) }.keyboardShortcut(.defaultAction).disabled(on.isEmpty) }.padding()
        }.frame(width: 440, height: 420)
    }
}

private struct ModelPage: View {
    let app: AppDelegate
    @Binding var file: SettingsFile
    @State private var month: Meter.Month?
    @State private var learned = 0
    @State private var key = ""
    @State private var hasKey = false
    var body: some View {
        Form {
            Section(L("Diesen Monat", "This month")) {
                let spent = month?.usage.cost ?? 0
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) { Text(spent, format: .currency(code: "USD").precision(.fractionLength(spent < 1 ? 3 : 2))).font(.system(size: 28, weight: .semibold)).monospacedDigit(); Text(L("von \(limit)", "of \(limit)")).foregroundStyle(.secondary) }
                    ProgressView(value: min(1, spent / max(0.01, file.monthlyLimitUSD))).tint(spent > file.monthlyLimitUSD * 0.8 ? .orange : Color(nsColor: Palette.low))
                }.padding(.vertical, 4)
                LabeledContent(L("Modellanfragen", "Model requests"), value: (month?.requests ?? 0).formatted())
                LabeledContent(L("Aus dem Gedächtnis erledigt", "Handled from memory"), value: (month?.cached ?? 0).formatted())
                LabeledContent(L("Prompt aus dem Cache", "Prompt served from cache"), value: share.formatted(.percent.precision(.fractionLength(0))))
                Stepper(value: $file.monthlyLimitUSD, in: 0.5...100, step: 0.5) { LabeledContent(L("Monatslimit", "Monthly limit"), value: limit) }
            }
            Section {
                Toggle(L("Wiederkehrende Aufträge merken", "Remember repeated requests"), isOn: $file.planCache)
                LabeledContent(L("Gemerkt", "Remembered")) { HStack { Text(learned.formatted()); Button(L("Leeren", "Clear")) { Task { await app.engine.plans.clear(); learned = 0 } }.disabled(learned == 0) } }
            } footer: { Text(L("Sätze wie „mach das Licht aus“ laufen beim zweiten Mal ohne Modell, also sofort und kostenlos.", "Sentences like “turn off the light” run without the model the second time, instantly and for free.")).foregroundStyle(.secondary) }
            Section(L("Anbieter", "Provider")) {
                StatusRow(title: "OpenRouter", detail: hasKey ? L("Schlüssel im Schlüsselbund", "Key in keychain") : L("Kein Schlüssel", "No key"), light: hasKey ? .good : .off) { KeyField(key: $key) { try? Secrets.write(key.trimmingCharacters(in: .whitespacesAndNewlines), Secrets.openRouter); key = ""; Settings.update { $0.apiKeyCommand = [] }; file.apiKeyCommand = []; app.engine.keyChanged(); Task { await look() } } }
                TextField(L("Modell", "Model"), text: $file.model.model)
                TextField(L("Bevorzugte Anbieter", "Preferred providers"), text: Binding(get: { file.model.providers.joined(separator: ", ") }, set: { file.model.providers = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }))
                TextField(L("Schnittstelle", "Endpoint"), text: $file.model.baseURL)
            }
        }.formStyle(.grouped).task { await look() }
    }
    private var share: Double { guard let u = month?.usage, u.prompt > 0 else { return 0 }; return Double(u.cached) / Double(u.prompt) }
    private var limit: String { file.monthlyLimitUSD.formatted(.currency(code: "USD")) }
    private func look() async { month = await app.engine.meter.month; learned = await app.engine.plans.count; let e = app.engine; hasKey = await Task.detached { e.hasKey }.value }
}

private struct AboutPage: View {
    let app: AppDelegate
    @Binding var file: SettingsFile
    @State private var notes: [String] = []
    var body: some View {
        Form {
            Section(L("Was diesen Mac verlässt", "What leaves this Mac")) {
                Text(L("Ton und Mikrofonaufnahmen nie. Dein Auftrag geht als Text an das Sprachmodell, dazu Gerätenamen und, wenn du Apps bedienen lässt, die sichtbaren Beschriftungen. Fragst du nach etwas, das man sehen muss, geht das Bild mit. OpenRouter leitet nur an Anbieter weiter, die laut ihren Angaben nichts speichern und nicht damit trainieren. Passwortfelder liest OpenSky nicht.",
                       "Audio never does. Your request goes to the language model as text, with device names and, when you let it control apps, the visible labels. If you ask about something that has to be seen, the picture goes along. OpenRouter only routes to providers that state they do not store it or train on it. OpenSky does not read password fields.")).fixedSize(horizontal: false, vertical: true)
                Toggle(L("Bilder und Bildschirm ansehen", "Look at pictures and the screen"), isOn: $file.pictures)
                Toggle(L("Gesprächsprotokoll auf diesem Mac führen", "Keep a conversation log on this Mac"), isOn: $file.journal)
                Button(L("Protokollordner zeigen", "Show log folder")) { Paths.ensure(Paths.logs); NSWorkspace.shared.open(Paths.logs) }
            }
            Section(L("Gemerkte Notizen", "Saved notes")) {
                if notes.isEmpty { Text(L("Sag zum Beispiel „Merk dir, dass ich abends warmes Licht mag“.", "Say, for example, “Remember that I like warm light in the evening”.")).foregroundStyle(.secondary) }
                ForEach(notes, id: \.self) { Text($0) }
            }
            Section("OpenSky \(OpenSky.version)") {
                Text(L("Freie Software unter der GNU AGPL 3.0 oder neuer. Wer eine geänderte Fassung weitergibt oder als Dienst anbietet, muss ihren Quelltext unter derselben Lizenz offenlegen. Ohne Gewähr.",
                       "Free software under the GNU AGPL 3.0 or later. Anyone who distributes a modified version or offers it as a service must publish its source under the same license. No warranty.")).fixedSize(horizontal: false, vertical: true)
            }
        }.formStyle(.grouped).task { notes = await app.engine.notes.all }
    }
}
