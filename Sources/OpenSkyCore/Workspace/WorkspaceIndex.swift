import AppKit
import ApplicationServices
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

public struct Match: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable { case project, file, setting, app, folder }
    public let title: String, url: URL, kind: Kind
    public var id: String { url.absoluteString }
    let key: String
    init(_ url: URL, _ kind: Kind, _ label: String? = nil, aliases: String = "") {
        self.url = url
        self.kind = kind
        title = label ?? url.lastPathComponent
        key = (title + " " + aliases).folded
    }
}

/// A small in-memory index for first paint. Spotlight fills in deeper matches asynchronously.
public actor WorkspaceIndex {
    static let home = FileManager.default.homeDirectoryForCurrentUser
    let roots: [URL]
    private var entries = [Match]()
    /// Choose the rarest adjacent byte pair, then verify the entire folded name.
    /// No copies of file contents or names are needed for the posting lists.
    private struct Names: Sendable {
        let items: [Match]
        private var pairs = [UInt16: [Int]]()
        init(_ items: [Match]) {
            self.items = items
            for (i, item) in items.enumerated() {
                for key in Self.keys(item.key) where pairs[key]?.last != i { pairs[key, default: []].append(i) }
            }
        }
        static func keys(_ text: String) -> [UInt16] {
            zip(text.utf8, text.utf8.dropFirst()).map { UInt16($0.0) << 8 | UInt16($0.1) }
        }
        func candidates(_ query: String) -> [Match] {
            var shortest: [Int]?
            for key in Self.keys(query) {
                guard let list = pairs[key] else { return [] }
                if list.count < (shortest?.count ?? Int.max) { shortest = list }
            }
            return shortest?.map { items[$0] } ?? []
        }
    }
    private var sources = Names([])
    private var sourceStamp = Date.distantPast
    private var indexing: Task<Names, Never>?
    private static let skip = Set([
        "node_modules", "DerivedData", "vendor", "target", "dist", "build", "venv", "__pycache__", "Pods", "Carthage", "Library",
        "out", "coverage", "Caches", "bin", "obj", "third_party", "cache", "tmp",
    ])
    public func warmFiles() async {
        if let indexing {
            sources = await indexing.value
            return
        }
        guard Date().timeIntervalSince(sourceStamp) > 180 else { return }
        let roots = roots
        let build = Task.detached(priority: .utility) {
            var files = [Match]()
            let timer = Stopwatch()
            var folders = roots.flatMap { Self.children($0) }.filter { $0.hasDirectoryPath }.map { ($0, 0) }
            var i = 0
            while i < folders.count, i < 1800, files.count < 15000, timer.ms < 1200, !Task.isCancelled {
                let (folder, depth) = folders[i]
                i += 1
                guard !Self.skip.contains(folder.lastPathComponent), folder.pathExtension != "app",
                    let info = try? folder.resourceValues(forKeys: [.isSymbolicLinkKey, .isUbiquitousItemKey, .isPackageKey]),
                    info.isSymbolicLink != true, info.isUbiquitousItem != true, info.isPackage != true
                else { continue }
                let children = Self.children(folder)
                for url in children.prefix(1000) where files.count < 15000 {
                    if url.hasDirectoryPath {
                        if depth < 8, folders.count < 2000 { folders.append((url, depth + 1)) }
                    } else if depth > 0 && !["o", "d", "pyc", "dylib", "a", "so"].contains(url.pathExtension) {
                        files.append(Match(url, .file))
                    }
                }
            }
            return Names(files)
        }
        indexing = build
        sources = await build.value
        sourceStamp = Date()
        indexing = nil
    }
    private var stamp = Date.distantPast
    public init(roots: [URL]? = nil) {
        self.roots = roots ?? ["Code", "Projects", "Developer"].map { Self.home.appendingPathComponent($0) }
    }
    static let labels = [
        "sound": "Ton Lautstärke", "wifi": "WLAN", "network": "Netzwerk", "displays": "Bildschirme Monitore",
        "appearance": "Erscheinungsbild", "wallpaper": "Hintergrundbild", "battery": "Batterie Akku", "keyboard": "Tastatur",
        "mouse": "Maus", "notifications": "Mitteilungen", "focus": "Fokus", "control_center": "Kontrollzentrum",
        "desktop_dock": "Schreibtisch Dock", "general": "Allgemein", "about": "Info", "software_update": "Softwareupdate",
        "storage": "Speicher", "language": "Sprache Region", "date_time": "Datum Uhrzeit", "sharing": "Freigaben",
        "login_items": "Anmeldeobjekte", "accessibility": "Bedienungshilfen", "privacy": "Datenschutz Sicherheit",
        "lock_screen": "Sperrbildschirm", "printers": "Drucker Scanner", "users": "Benutzer Gruppen", "screen_time": "Bildschirmzeit",
    ]
    static func children(_ folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
    }
    public func refresh() {
        var list = SystemTool.pages.compactMap { k, v -> Match? in
            guard let url = URL(string: "x-apple.systempreferences:" + v) else { return nil }
            let en = k.replacingOccurrences(of: "_", with: " ").capitalized
            return Match(url, .setting, L(Self.labels[k] ?? en, en), aliases: en + (Self.labels[k] ?? ""))
        }
        for root in roots {
            for dir in Self.children(root) where dir.hasDirectoryPath && Self.inside(dir, root) && Self.folder(dir) {
                list.append(Match(dir, .project))
                list += Self.children(dir).prefix(250).map {
                    Match($0, $0.hasDirectoryPath ? .folder : .file, aliases: dir.lastPathComponent)
                }
            }
        }
        for dir in [
            URL(fileURLWithPath: "/Applications"), URL(fileURLWithPath: "/System/Applications"),
            Self.home.appendingPathComponent("Applications"),
        ] {
            list += Self.children(dir).filter { $0.pathExtension == "app" }.map {
                Match($0, .app, $0.deletingPathExtension().lastPathComponent)
            }
        }
        var unique = Set<String>()
        entries = list.filter { unique.insert($0.id).inserted }.sorted { $0.title < $1.title }
        stamp = Date()
    }
    static func folder(_ url: URL) -> Bool {
        guard let v = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isPackageKey]) else { return false }
        return v.isDirectory == true && v.isPackage != true && v.isSymbolicLink != true
    }
    static func inside(_ url: URL, _ root: URL) -> Bool {
        url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(root.resolvingSymlinksInPath().standardizedFileURL.path + "/")
    }
    public func find(_ query: String, projectOnly: Bool = false) -> [Match] {
        if Date().timeIntervalSince(stamp) > 60 { refresh() }
        let q = query.folded
        var hits = [[Match]](repeating: [], count: 3)
        let deep = !projectOnly && q.count >= 2
        for item in [entries, deep ? sources.candidates(q) : []].joined() {
            if (projectOnly || q.isEmpty) && item.kind != .project { continue }
            guard item.key.contains(q) || q.isEmpty else { continue }
            let rank = item.key == q ? 0 : item.key.hasPrefix(q) ? 1 : 2
            if hits[rank].count < 32 { hits[rank].append(item) }
        }
        var unique = Set<String>()
        var result = [Match]()
        for hit in hits.joined() where unique.insert(hit.id).inserted {
            result.append(hit)
            if result.count == 32 { break }
        }
        return result
    }
    public nonisolated static func spotlight(_ query: String) async -> [Match] {
        let terms = query.words.prefix(6)
        guard query.folded.count >= 2, !terms.isEmpty else { return [] }
        let predicate = terms.map { "kMDItemFSName == '*\($0)*'cd" }.joined(separator: " && ")
        guard let output = try? await LocalRead.run("mdfind", ["-0", "-onlyin", home.path, predicate]) else { return [] }
        return output.split(separator: "\0").lazy.compactMap { path -> Match? in
            guard path.hasPrefix(home.path + "/"), !path.hasPrefix(home.path + "/Library/"), !path.contains("/."),
                !path.contains("/node_modules/")
            else { return nil }
            let url = URL(fileURLWithPath: String(path))
            return Match(url, url.hasDirectoryPath ? .folder : .file)
        }.prefix(32).map { $0 }
    }
    public func resolve(_ query: String) throws -> Match {
        guard !query.folded.isEmpty else { throw SkyError("Projektname fehlt.", .ambiguous) }
        let hits = find(query, projectOnly: true)
        let exact = hits.filter { $0.key == query.folded }
        let choices = exact.isEmpty ? hits : exact
        guard choices.count == 1, let hit = choices.first, Self.folder(hit.url), roots.contains(where: { Self.inside(hit.url, $0) })
        else {
            throw SkyError(
                hits.isEmpty
                    ? "Kein Projekt gefunden." : "Mehrere Projekte gefunden. " + hits.prefix(5).map(\.title).joined(separator: ", "),
                .ambiguous)
        }
        return hit
    }
    public func inspect(_ name: String) async throws -> String {
        let root = try resolve(name).url
        let commands = [
            ("Status", ["status", "--short", "--branch", "--untracked-files=normal"]), ("Verlauf", ["log", "-4", "--format=%h %s"]),
            ("Änderungen", ["diff", "--no-ext-diff", "--no-textconv", "--stat", "HEAD"]),
        ]
        var sections = [String](repeating: "", count: 4)
        await withTaskGroup(of: (Int, String).self) { group in
            for (i, pair) in commands.enumerated() {
                group.addTask {
                    let argv =
                        ["--no-pager", "--no-optional-locks", "-c", "core.fsmonitor=false", "-c", "diff.external=", "-C", root.path]
                        + pair.1
                    do {
                        let text = try await LocalRead.run("git", argv)
                        return (i, pair.0 + "\n" + (text.isEmpty ? "–" : text.clipped(1500)))
                    } catch { return (i, pair.0 + " nicht verfügbar") }
                }
            }
            group.addTask { (3, Self.diagnostics(root)) }
            for await (i, value) in group { sections[i] = value }
        }
        try Task.checkCancellation()
        return sections.map { Trace.clean(.string($0)).string ?? "" }.joined(separator: "\n\n")
    }
    nonisolated static func diagnostics(_ root: URL) -> String {
        let files = [root, root.appendingPathComponent(".build"), root.appendingPathComponent("logs")].flatMap { folder in
            children(folder).filter { $0.pathExtension == "log" && inside($0, root) }
        }.compactMap { url -> (Date, URL)? in
            guard
                let info = try? url.resourceValues(forKeys: [
                    .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey, .isUbiquitousItemKey,
                ]), info.isRegularFile == true, info.isSymbolicLink != true, info.isUbiquitousItem != true
            else { return nil }
            return (info.contentModificationDate ?? .distantPast, url)
        }.sorted { $0.0 > $1.0 }
        for (date, url) in files.prefix(3) {
            guard let f = try? FileHandle(forReadingFrom: url) else { continue }
            defer { try? f.close() }
            guard let size = try? f.seekToEnd() else { continue }
            try? f.seek(toOffset: size > 65536 ? size - 65536 : 0)
            guard let d = try? f.read(upToCount: 65536) else { continue }
            let lines = String(decoding: d, as: UTF8.self).split(separator: "\n").filter {
                $0.localizedCaseInsensitiveContains("error") || $0.localizedCaseInsensitiveContains("failed")
            }
            if !lines.isEmpty {
                return "\(url.lastPathComponent) · \(date.formatted())\n" + lines.suffix(6).joined(separator: "\n").clipped(1600)
            }
        }
        return "Keine Fehler in den geprüften Log-Enden. Buildstatus unbekannt."
    }
}

// Fixed executables and argument vectors only. No shell, pager, prompts or optional Git writes.
enum LocalRead {
    static func run(_ program: String, _ arguments: [String]) async throws -> String {
        let p = Process()
        let pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/" + program)
        p.arguments = arguments
        p.environment = [
            "PATH": "/usr/bin:/bin", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "GIT_TERMINAL_PROMPT": "0",
            "GIT_ALLOW_PROTOCOL": "", "GIT_NO_LAZY_FETCH": "1",
        ]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try p.run()
            if Task.isCancelled { p.terminate() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if p.isRunning { p.terminate() } }
            let text: String = try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    var data = Data()
                    while data.count < 65536, let chunk = try? pipe.fileHandleForReading.read(upToCount: 65536 - data.count),
                        !chunk.isEmpty
                    { data.append(chunk) }
                    try? pipe.fileHandleForReading.close()
                    p.waitUntilExit()
                    if p.terminationStatus != 0 && data.count < 65536 {
                        continuation.resume(throwing: SkyError("Abfrage fehlgeschlagen."))
                    } else {
                        continuation.resume(returning: String(decoding: data, as: UTF8.self))
                    }
                }
            }
            try Task.checkCancellation()
            return text
        } onCancel: {
            if p.isRunning { p.terminate() }
        }
    }
}

public enum FocusContext {
    public static func read(_ app: FrontApp, selection: Bool = false) -> String {
        guard app.pid > 0, AXIsProcessTrusted(),
            !["password", "keychain", "bitwarden", "keepass", "wallet", "passwort"].contains(where: app.bundle.lowercased().contains)
        else { return app.name }
        let ax = AXUIElementCreateApplication(app.pid)
        AXUIElementSetMessagingTimeout(ax, 0.15)
        func attr(_ node: AXUIElement, _ name: String) -> CFTypeRef? {
            var out: CFTypeRef?
            return AXUIElementCopyAttributeValue(node, name as CFString, &out) == .success ? out : nil
        }
        func child(_ key: String) -> AXUIElement? {
            guard let obj = attr(ax, key), CFGetTypeID(obj) == AXUIElementGetTypeID() else { return nil }
            let node = obj as! AXUIElement
            AXUIElementSetMessagingTimeout(node, 0.15)
            return node
        }
        var parts = [app.name]
        if let window = child(kAXFocusedWindowAttribute) {
            if let title = attr(window, kAXTitleAttribute) as? String { parts.append(title.clipped(180)) }
            if let doc = attr(window, kAXDocumentAttribute) as? String, let url = URL(string: doc), url.isFileURL {
                parts.append(url.lastPathComponent)
                let path = url.pathComponents
                if let i = path.firstIndex(where: ["Code", "Projects", "Developer"].contains), i + 1 < path.count {
                    parts.append("Projekt " + path[i + 1])
                }
            }
        }
        if selection, let node = child(kAXFocusedUIElementAttribute),
            (attr(node, kAXSubroleAttribute) as? String) != kAXSecureTextFieldSubrole,
            let text = attr(node, kAXSelectedTextAttribute) as? String, !text.isEmpty
        {
            parts.append(text.clipped(2400))
        }
        return parts.map { Trace.clean(.string($0)).string ?? "" }.joined(separator: " · ")
    }
}

struct WorkspaceTool: Tool {
    let index: WorkspaceIndex
    let name = "workspace"
    let summary =
        "Open project folders in Finder with open_project. Find local files, projects, apps or settings by name. inspect bundles git status, history, diff stats and build log errors for a project. focus reads current window and document, selection includes selected text. Use only on request."
    var parameters: JSON {
        Schema.object(
            [
                "action": Schema.choice(["find", "inspect", "focus", "selection", "open_project"]),
                "query": Schema.text("Name or project"),
            ], ["action"])
    }
    func risk(_ a: JSON) async -> Risk {
        if a["action"].string == "open_project" { return .confirm("Projekt im Finder öffnen? " + (a["query"].string ?? "")) }
        let type = [
            "focus": "Fenstertitel und Dokumentname", "selection": "Fenstertitel und markierter Text",
            "inspect": "Git-Übersicht und Logfehler", "find": "Lokale Treffer",
        ]
        return .confirm((type[a["action"].string ?? ""] ?? "Kontext") + " an das Modell senden? " + (a["query"].string ?? ""))
    }
    func run(_ a: JSON, _ x: ToolContext) async throws -> ToolOutput {
        let query = a["query"].string ?? ""
        switch a["action"].string {
        case "open_project":
            let match = try await index.resolve(query)
            try Task.checkCancellation()
            guard
                try await NSWorkspace.shared.open(match.url, configuration: NSWorkspace.OpenConfiguration()).bundleIdentifier
                    == "com.apple.finder"
            else { throw SkyError("Finder konnte den Ordner nicht öffnen.") }
            return .done("Im Finder geöffnet · " + match.title)
        case "inspect": return ToolOutput(try await index.inspect(query))
        case "focus", "selection": return ToolOutput(FocusContext.read(x.app, selection: a["action"].string == "selection"))
        default:
            guard !query.folded.isEmpty else { throw SkyError("Suchbegriff fehlt.", .invalid) }
            var matches = await index.find(query)
            if matches.count < 6 { matches += await WorkspaceIndex.spotlight(query) }
            return ToolOutput(
                matches.isEmpty
                    ? "Keine Treffer"
                    : matches.prefix(10).map { "\($0.kind.rawValue) \($0.title) \($0.url.path)" }.joined(separator: "\n").clipped(2200)
            )
        }
    }
}
