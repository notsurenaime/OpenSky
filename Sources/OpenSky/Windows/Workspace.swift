import EventKit
import OpenSkyCore
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UserNotifications

private enum Pane: Int, CaseIterable {
    case search, jobs, memory, activity
    var title: String { ["Suche", "Aufträge", "Gedächtnis", "Aktivität"][rawValue] }
    var icon: String { ["magnifyingglass", "square.stack.3d.up", "brain", "waveform.path.ecg"][rawValue] }
}
extension Match.Kind {
    fileprivate var symbol: String {
        switch self {
        case .file: "doc"
        case .project: "curlybraces"
        case .setting: "gearshape"
        case .app: "app.dashed"
        case .folder: "folder"
        }
    }
}
extension SkyJob.State {
    fileprivate var label: String {
        switch self {
        case .running: "Läuft"
        case .queued: "Wartet"
        case .done: "Fertig"
        case .cancelled: "Abgebrochen"
        case .failed: "Prüfen"
        case .interrupted: "Unterbrochen"
        }
    }
}

struct WorkspaceView: View {
    let engine: Engine, signals: Signals, front: FrontApp
    @State private var pane = Pane.search
    @State private var query = ""
    @State private var job = ""
    @State private var note = ""
    @State private var status = ""
    @State private var context = ""
    @State private var rows = [Match]()
    @State private var selected = 0
    @State private var searchMS = 0.0
    @State private var detail = ""
    @State private var allowWeb = false
    @State private var loading = false
    @State private var inspecting: Task<Void, Never>?
    @State private var jobs = [SkyJob]()
    @State private var notes = [String]()
    @State private var stats = [String]()
    @State private var prefs = Settings.current
    @State private var lifeLookup: Task<Void, Never>?
    @State private var lifeDay = Date()
    @State private var group = "app"
    @State private var lifeResult = ""
    @State private var lifeBusy = false
    @State private var month: Meter.Month?
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) var reduce
    init(engine: Engine, signals: Signals, front: FrontApp, page: Int = 0) {
        self.engine = engine
        self.signals = signals
        self.front = front
        _pane = State(initialValue: Pane(rawValue: page) ?? .search)
    }
    @Environment(\.colorScheme) var colors
    private var accent: Color { colors == .dark ? Color(red: 0.66, green: 0.71, blue: 1) : Color(red: 0.26, green: 0.28, blue: 0.75) }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: "cloud.fill").foregroundStyle(accent.gradient).font(.title2)
                Text("Sky").font(.title3.bold()).padding(.trailing, 14)
                ForEach(Pane.allCases, id: \.self) { p in
                    Button {
                        pane = p
                    } label: {
                        Label(p.title, systemImage: p.icon).font(.system(size: 13, weight: .medium))
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .foregroundStyle(pane == p ? accent : Color.secondary)
                            .background(pane == p ? accent.opacity(0.12) : .clear, in: Capsule())
                            .contentShape(Capsule())
                    }.buttonStyle(.plain).keyboardShortcut(KeyEquivalent(Character(String(p.rawValue + 1))), modifiers: .command)
                }
                Spacer()
                if jobs.contains(where: \.active) {
                    ProgressView().controlSize(.small)
                    Text("\(jobs.count(where:\.active))").monospacedDigit()
                }
            }.padding(.horizontal, 24).padding(.top, 22).padding(.bottom, 14)
            Divider()
            Group {
                switch pane {
                case .search: search
                case .jobs: tasks
                case .memory: memory
                case .activity: activity
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            HStack {
                if !status.isEmpty {
                    Text(status).foregroundStyle(.orange).lineLimit(2)
                } else if pane == .search {
                    Text("↑ ↓  Auswählen     ↩  Öffnen     ⌘ ↩  Im Finder")
                    Spacer()
                    Text("\(rows.count) Treffer   ·   Index \(searchMS.formatted(.number.precision(.fractionLength(1)))) ms")
                        .monospacedDigit()
                } else {
                    Text("⌘ 1–4   Bereich wechseln")
                }
                if !status.isEmpty || pane != .search { Spacer(minLength: 0) }
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 24).frame(height: 35)
        }.background(.regularMaterial).tint(accent)
            .onChange(of: pane) { _, _ in
                status = ""
                inspecting?.cancel()
                focused = true
                prefs = Settings.current
            }
            .onExitCommand {
            if !detail.isEmpty { inspecting?.cancel(); detail = "" }
            else if pane == .search && !query.isEmpty { query = "" }
            else { NSApp.keyWindow?.performClose(nil) }
        }
        .background(Button("") { NSApp.keyWindow?.performClose(nil) }.keyboardShortcut("w").hidden())
        .onDisappear { inspecting?.cancel() }
            .animation(reduce ? nil : .easeOut(duration: 0.13), value: pane)
            .task { for await next in await engine.jobs.changes() { jobs = next } }
            .task { context = await Task.detached { FocusContext.read(front) }.value }
    }

    private func field(_ placeholder: String, _ value: Binding<String>, _ icon: String, submit: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(accent)
            TextField(placeholder, text: value).textFieldStyle(.plain).focused($focused).onSubmit(submit)
            if !value.wrappedValue.isEmpty {
                Button {
                    value.wrappedValue = ""
                    focused = true
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }.buttonStyle(.plain).help("Leeren")
            }
        }.font(.system(size: 18)).padding(15)
            .background(.background.opacity(0.6), in: RoundedRectangle(cornerRadius: 15))
            .overlay(RoundedRectangle(cornerRadius: 15).stroke(.quaternary))
    }
    private var search: some View {
        VStack(alignment: .leading, spacing: 12) {
            field("Projekte, Dateien, Apps und Einstellungen", $query, "magnifyingglass") { openSelected() }
                .onKeyPress(.downArrow) {
                    selected = min(max(0, rows.count - 1), selected + 1)
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    selected = max(0, selected - 1)
                    return .handled
                }
                .background(Button("") { openSelected(reveal: true) }.keyboardShortcut(.return, modifiers: .command).hidden())
            if query.isEmpty && !context.isEmpty {
                Label(context, systemImage: "macwindow").font(.callout).lineLimit(1).foregroundStyle(.secondary).help(context)
            }
            if detail.isEmpty {
                HStack {
                    Text(query.isEmpty ? "Projekte" : "Treffer").font(.headline)
                    if loading { ProgressView().controlSize(.mini) }
                    Spacer()
                    if rows.indices.contains(selected), rows[selected].kind == .project {
                        Button("Projekt prüfen") { inspect(rows[selected]) }.keyboardShortcut("i").buttonStyle(.borderless)
                    }
                }
                if rows.isEmpty && !loading {
                    ContentUnavailableView(
                        "Keine Treffer", systemImage: "magnifyingglass", description: Text("Versuche einen kürzeren Namen."))
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 3) {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { i, r in
                                HStack(spacing: 12) {
                                    Image(systemName: r.kind.symbol).font(.title3).foregroundStyle(accent).frame(width: 30)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(r.title).font(.system(size: 14, weight: .medium)).lineLimit(1)
                                        Text(
                                            r.kind == .setting
                                                ? "Systemeinstellungen"
                                                : (r.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
                                        )
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                    }
                                    Spacer()
                                    if i == selected { Image(systemName: "return").foregroundStyle(.secondary) }
                                }.padding(.horizontal, 12).padding(.vertical, 8)
                                    .background(i == selected ? accent.opacity(0.11) : .clear, in: RoundedRectangle(cornerRadius: 11))
                                    .contentShape(Rectangle()).id(i)
                                    .onTapGesture(count: 2) {
                                        selected = i
                                        openSelected()
                                    }
                                    .onTapGesture {
                                        selected = i
                                        focused = true
                                    }
                                    .contextMenu {
                                        Button("Öffnen") {
                                            selected = i
                                            openSelected()
                                        }
                                        if r.kind == .project { Button("Projekt prüfen") { inspect(r) } }
                                        if r.url.isFileURL {
                                            Button("Im Finder zeigen") {
                                                selected = i
                                                openSelected(reveal: true)
                                            }
                                        }
                                    }
                            }
                        }
                    }.onChange(of: selected) { _, v in proxy.scrollTo(v) }
                }
            } else {
                HStack {
                    Button("Zurück zu den Treffern", systemImage: "chevron.left") {
                        inspecting?.cancel()
                        detail = ""
                    }.buttonStyle(.borderless)
                    Spacer()
                    Button("Für Analyse übernehmen") {
                        job = detail.clipped(3500) + "\n\n"
                        allowWeb = false
                        pane = .jobs
                    }
                    .help("Kopiert den Bericht in einen Entwurf. Erst Starten sendet ihn an das Modell.")
                }
                ScrollView {
                    Text(detail).font(.system(.body, design: .monospaced)).textSelection(.enabled).frame(
                        maxWidth: .infinity, alignment: .leading)
                }
            }
        }.padding(.horizontal, 24).padding(.top, 18)
            .onAppear {
                focused = true
                detail = ""
            }
            .onChange(of: query) { _, _ in
                inspecting?.cancel()
                rows = []
                detail = ""
                status = ""
                selected = 0
            }
            .task { await engine.workspace.warmFiles() }
            .task(id: query) {
                let input = query
                loading = true
                selected = 0
                let timer = DispatchTime.now()
                let fast = await engine.workspace.find(input)
                guard !Task.isCancelled else { return }
                searchMS = Double(DispatchTime.now().uptimeNanoseconds - timer.uptimeNanoseconds) / 1_000_000
                rows = fast
                if input.folded.count >= 2 {
                    try? await Task.sleep(for: .milliseconds(125))
                    guard !Task.isCancelled else { return }
                    let more = await WorkspaceIndex.spotlight(input)
                    let updated = await engine.workspace.find(input)
                    guard !Task.isCancelled else { return }
                    var existing = Set(fast.map(\.id))
                    rows += (updated + more).filter { existing.insert($0.id).inserted }
                }
                loading = false
            }
    }
    private func inspect(_ hit: Match) {
        inspecting?.cancel()
        detail = "Prüfe \(hit.title) …"
        inspecting = Task {
            do {
                let report = try await engine.workspace.inspect(hit.title)
                if !Task.isCancelled { detail = hit.title + "\n\n" + report }
            } catch { if !Task.isCancelled { detail = error.localizedDescription } }
        }
    }
    private func openSelected(reveal: Bool = false) {
        guard detail.isEmpty, rows.indices.contains(selected) else { return }
        let item = rows[selected]
        if reveal && item.url.isFileURL {
            NSWorkspace.shared.activateFileViewerSelecting([item.url])
        } else if !NSWorkspace.shared.open(item.url) {
            status = "Öffnen fehlgeschlagen."
        }
    }
    private func card<Content: View>(@ViewBuilder _ block: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 11, content: block).frame(maxWidth: .infinity, alignment: .leading).padding(16)
            .background(.background.opacity(0.55), in: RoundedRectangle(cornerRadius: 16))
    }
    private func submit(_ text: String, web: Bool? = nil) {
        Task {
            do {
                try await engine.jobs.submit(text, web: web ?? allowWeb)
                if job == text {
                    job = ""
                    allowWeb = false
                }
                status = ""
            } catch { status = error.localizedDescription }
        }
    }
    private var tasks: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if job.contains("\n") || job.count > 300 {
                    Text("Auftragsentwurf · \(job.count) / 4000").font(.headline)
                    Spacer()
                    Button("Leeren") { job = "" }
                } else {
                    field("Analyse oder Recherche starten", $job, "square.stack.3d.up") { submit(job) }
                }
                Button("Starten") { submit(job) }.controlSize(.large).buttonStyle(.borderedProminent).disabled(
                    job.isEmpty || job.count > 4000)
            }
            HStack {
                Text("Starten sendet den Text an dein Modell · zwei parallel").foregroundStyle(.secondary)
                Spacer()
                Toggle("Websuche erlauben", isOn: $allowWeb).disabled(prefs.searchURL.isEmpty)
            }
            if job.contains("\n") || job.count > 300 {
                TextEditor(text: $job).frame(height: 120).font(.body).clipShape(RoundedRectangle(cornerRadius: 8))
            }
            if jobs.isEmpty {
                ContentUnavailableView(
                    "Keine Aufträge", systemImage: "tray",
                    description: Text("Du kannst während einer Analyse weiter mit Sky sprechen.")
                ).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(jobs.reversed()) { row in
                            card {
                                HStack {
                                    if row.active { ProgressView().controlSize(.small) }
                                    Text(row.state.label).foregroundStyle(accent).bold()
                                    Text(row.step).foregroundStyle(.secondary)
                                    if row.web { Image(systemName: "globe").help("Websuche erlaubt") }
                                    Spacer()
                                    Text(row.created, style: .time).foregroundStyle(.secondary)
                                    if row.active {
                                        Button("Stopp") { Task { await engine.jobs.cancel(row.id) } }
                                    } else {
                                        Button("Erneut") { submit(row.request, web: row.web) }
                                        Button {
                                            Task { await engine.jobs.remove(row.id) }
                                        } label: {
                                            Image(systemName: "trash")
                                        }.help("Entfernen")
                                    }
                                }
                                Text(row.request).bold().textSelection(.enabled)
                                if !row.result.isEmpty { Text(row.result).textSelection(.enabled) }
                                Text(
                                    "\(row.short)  ·  \(row.calls) Modellaufrufe  ·  \(row.cost.formatted(.currency(code:"USD").precision(.fractionLength(5))))"
                                ).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }.padding(22).onAppear { focused = true }
    }
    private func loadLife() {
        let start = LifeLog.day(lifeDay)
        let grouping = group
        lifeBusy = true
        lifeResult = ""
        lifeLookup = Task {
            defer { lifeBusy = false }
            do {
                let values = try await LifeLog.usage(start, group: grouping)
                if !Task.isCancelled && prefs.lifeEnabled {
                    lifeResult = values.isEmpty ? "Keine Daten" : values.joined(separator: "\n")
                }
            } catch { if !Task.isCancelled && prefs.lifeEnabled { lifeResult = error.localizedDescription } }
        }
    }
    private func addNote() {
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 240 else {
            status = "1 bis 240 Zeichen"
            return
        }
        Task {
            do {
                _ = try await NotesTool(engine.notes).run(["action": "keep", "text": .string(text)], ToolContext())
                notes = await engine.notes.all
                note = ""
                status = ""
            } catch { status = error.localizedDescription }
        }
    }
    private var memory: some View {
        ScrollView {
            VStack(spacing: 16) {
                card {
                    Toggle(isOn: $prefs.lifeEnabled) {
                        HStack {
                            Text("Lifelog verwenden")
                            Spacer()
                        }
                    }.toggleStyle(.switch).font(.headline)
                        .onChange(of: prefs.lifeEnabled) { _, v in
                            Settings.update { $0.lifeEnabled = v }
                            lifeLookup?.cancel()
                            lifeResult = ""
                        }
                    Text("Aktive Minuten aus deiner Codex-Verbindung. Hier lokal sichtbar. Modellzugriff nur nach Bestätigung.")
                        .foregroundStyle(.secondary)
                    if prefs.lifeEnabled {
                        HStack {
                            DatePicker("Tag", selection: $lifeDay, in: ...Date(), displayedComponents: .date).fixedSize()
                            Picker("Nach", selection: $group) {
                                Text("App").tag("app")
                                Text("Kategorie").tag("category")
                                Text("Gerät").tag("device")
                                Text("Stunde").tag("hour")
                            }.frame(width: 180)
                            Spacer()
                            if lifeBusy { ProgressView().controlSize(.small) }
                            Button("Abrufen") { loadLife() }
                        }.disabled(lifeBusy).onChange(of: lifeDay) { lifeResult = "" }.onChange(of: group) { lifeResult = "" }
                        if !lifeResult.isEmpty { Text(lifeResult).monospacedDigit().textSelection(.enabled).lineSpacing(5) }
                    }
                }
                card {
                    Text("Persönliche Notizen").font(.headline)
                    Text("Diese Notizen erhält das Modell bei Gesprächen mit Sky.").foregroundStyle(.secondary)
                    HStack {
                        TextField("Neue Notiz", text: $note).textFieldStyle(.roundedBorder).onSubmit(addNote)
                        Button("Merken", action: addNote).disabled(note.isEmpty)
                    }
                    ForEach(notes, id: \.self) { value in
                        Divider()
                        HStack {
                            Text(value).textSelection(.enabled)
                            Spacer()
                            Button {
                                Task {
                                    await engine.notes.forget(value)
                                    notes = await engine.notes.all
                                }
                            } label: {
                                Image(systemName: "trash")
                            }.help("Vergessen")
                        }
                    }
                }
            }.padding(22)
        }.task { notes = await engine.notes.all }.onDisappear {
            lifeLookup?.cancel()
            lifeResult = ""
        }
    }
    private func alerts(_ title: String, _ key: WritableKeyPath<SettingsFile, Bool>) -> some View {
        Toggle(
            isOn: Binding(
                get: { prefs[keyPath: key] },
                set: { value in
                    Task {
                        if value {
                            do {
                                guard try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) else {
                                    status = "Mitteilungen für OpenSky sind deaktiviert."
                                    return
                                }
                                if key == \.notifyMeetings, !(try await EKEventStore().requestFullAccessToEvents()) {
                                    status = "Kalenderzugriff fehlt."
                                    return
                                }
                            } catch {
                                status = error.localizedDescription
                                return
                            }
                        }
                        prefs[keyPath: key] = value
                        Settings.update { $0[keyPath: key] = value }
                        signals.refresh(engine)
                        status = ""
                    }
                })
        ) {
            HStack {
                Text(title)
                Spacer()
            }
        }.toggleStyle(.switch)
    }
    private var activity: some View {
        ScrollView {
            VStack(spacing: 15) {
                card {
                    HStack {
                        Text("Modellkosten · aktueller Monat").font(.headline)
                        Spacer()
                        if let m = month {
                            Text(m.usage.cost.formatted(.currency(code: "USD").precision(.fractionLength(4)))).monospacedDigit().bold()
                        }
                    }
                    if let m = month {
                        if prefs.monthlyLimitUSD > 0 { ProgressView(value: min(1, m.usage.cost / prefs.monthlyLimitUSD)) }
                        Text(
                            "\(m.requests) Aufrufe   ·   \(m.cached) gespeicherte Pläne genutzt   ·   "
                                + (prefs.monthlyLimitUSD > 0
                                    ? prefs.monthlyLimitUSD.formatted(.currency(code: "USD")) + " Limit" : "Ohne Limit")
                        ).foregroundStyle(.secondary)
                    }
                }
                card {
                    Text("Hinweise").font(.headline)
                    alerts("Auftrag abgeschlossen oder fehlgeschlagen", \.notifyJobs)
                    alerts("Budget bei 80 % und 100 %", \.notifyBudget)
                    alerts("Kalendertermin in zehn Minuten", \.notifyMeetings)
                    Divider()
                    Toggle(isOn: $prefs.saveJobs) {
                        HStack {
                            Text("Aufträge lokal behalten")
                            Spacer()
                        }
                    }.toggleStyle(.switch)
                        .onChange(of: prefs.saveJobs) { _, v in
                            Settings.update { $0.saveJobs = v }
                            Task { await engine.jobs.retain(v) }
                        }
                    Text("Bis zu 40 Aufträge und Ergebnisse. Ausschalten löscht das lokale Archiv.").font(.caption).foregroundStyle(
                        .secondary)
                }
                card {
                    Text("Musikstart · letzte 7 Tage · ms").font(.headline)
                    ForEach(stats, id: \.self) { Text($0).monospacedDigit() }
                    Text("p50 ist der Median. p90 ist die Schwelle für 90 % der Starts. Ein Strich bedeutet, dass Messdaten fehlen.")
                        .foregroundStyle(.secondary)
                }
            }.padding(22)
        }.task {
            month = await engine.meter.current()
            stats = await Task.detached { Report.streaming() }.value
        }
    }
}
