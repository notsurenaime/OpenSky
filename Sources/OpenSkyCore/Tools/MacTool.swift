// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import ApplicationServices
import CoreAudio
import AudioToolbox
import Foundation
import IOKit.ps

public struct InstalledApp: Sendable, Hashable { public var name: String, url: URL }

public actor AppIndex {
    private var apps: [InstalledApp] = []
    private var stamp = Date.distantPast
    public init() {}
    public func all() -> [InstalledApp] {
        if Date().timeIntervalSince(stamp) < 300 { return apps }
        var found: [String: InstalledApp] = [:]
        for base in ["/System/Applications", "/System/Applications/Utilities", "/System/Library/CoreServices", "/Applications", "/Applications/Utilities", NSHomeDirectory() + "/Applications"] {
            for u in (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: base), includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [] where u.pathExtension == "app" {
                if base.hasSuffix("CoreServices"), u.lastPathComponent != "Finder.app" { continue }
                let n = (FileManager.default.displayName(atPath: u.path) as NSString).deletingPathExtension
                found[n.folded] = InstalledApp(name: n, url: u)
                let raw = u.deletingPathExtension().lastPathComponent
                if found[raw.folded] == nil { found[raw.folded] = InstalledApp(name: n, url: u) }
            }
        }
        apps = found.values.sorted { $0.name < $1.name }
        keyed = found
        stamp = Date()
        return apps
    }
    private var keyed: [String: InstalledApp] = [:]
    public func find(_ name: String) throws -> InstalledApp {
        _ = all()
        let k = name.folded
        if let a = keyed[k] { return a }
        let near = Set(keyed.filter { !k.isEmpty && ($0.key.contains(k) || k.contains($0.key) && $0.key.count > 3) }.values)
        if near.count == 1 { return near.first! }
        if near.isEmpty { throw SkyError(L("„\(name)“ ist nicht installiert.", "“\(name)” is not installed.")) }
        // "Chrome" should prefer "Google Chrome" over "Chrome Remote Desktop Host".
        let ending = near.filter { $0.name.folded.hasSuffix(k) }
        if ending.count == 1 { return ending.first! }
        throw SkyError(L("Welche App? ", "Which app? ") + near.map(\.name).sorted().prefix(6).joined(separator: ", "), .ambiguous)
    }
}

/// System output volume through Core Audio.
enum Volume {
    private static func device() -> AudioDeviceID? {
        var id = AudioDeviceID(0), size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id) == noErr && id != 0 ? id : nil
    }
    private static func address(_ s: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: s, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    }
    static var percent: Int? {
        guard let d = device() else { return nil }
        var a = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume), v = Float32(0), n = UInt32(4)
        return AudioObjectGetPropertyData(d, &a, 0, nil, &n, &v) == noErr ? Int((v * 100).rounded()) : nil
    }
    static func set(_ p: Int) -> Bool {
        guard let d = device() else { return false }
        var a = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume), v = Float32(max(0, min(100, p))) / 100
        return AudioObjectSetPropertyData(d, &a, 0, nil, 4, &v) == noErr
    }
    static func mute(_ on: Bool) -> Bool {
        guard let d = device() else { return false }
        var a = address(kAudioDevicePropertyMute), v: UInt32 = on ? 1 : 0
        return AudioObjectSetPropertyData(d, &a, 0, nil, 4, &v) == noErr
    }
}

public struct MacTool: Tool {
    let apps: AppIndex
    public init(_ a: AppIndex) { apps = a }
    public let name = "mac"
    public let summary = "This Mac: open, switch to, hide or quit apps, open a web address or a website's own search URL in the default browser, system volume, arrange the front window, copy text, battery and clock. To open a website or search a site, prefer open_url with a full https URL over clicking."
    public var parameters: JSON {
        Schema.object([
            "action": Schema.choice(["open_app", "quit_app", "hide_app", "open_url", "volume", "volume_change", "mute", "unmute", "window", "copy", "read_clipboard", "info"]),
            "app": Schema.text(), "url": Schema.text(), "value": Schema.number("percent or signed points"),
            "place": Schema.choice(["left", "right", "top", "bottom", "full", "center", "minimize", "next_screen"]),
            "text": ["type": "string", "maxLength": 20000], "more": moreField,
        ], ["action"])
    }
    public func repeatable(_ a: JSON) -> Bool { !["info", "copy", "read_clipboard"].contains(a["action"].string ?? "") && a["more"].bool != true }

    public func run(_ a: JSON, _ x: ToolContext) async throws -> ToolOutput {
        switch a["action"].string {
        case "open_app":
            let app = try await apps.find(a["app"].string ?? "")
            let c = NSWorkspace.OpenConfiguration()
            c.activates = true
            let r = try await NSWorkspace.shared.openApplication(at: app.url, configuration: c)
            let pid = r.processIdentifier
            // Later steps read the front window, so wait until the switch really happened.
            for _ in 0..<40 where NSWorkspace.shared.frontmostApplication?.processIdentifier != pid { try await Task.sleep(for: .milliseconds(25)) }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
                return ToolOutput("Application launched but focus is unconfirmed. Verify before acting.").without()
            }
            return .done(app.name)
        case "quit_app", "hide_app":
            let app = try await apps.find(a["app"].string ?? x.app.name)
            let running = NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.standardizedFileURL == app.url.standardizedFileURL }
            guard !running.isEmpty else { return .done(L("\(app.name) läuft nicht", "\(app.name) is not running")) }
            let quit = a["action"].string == "quit_app"
            // A normal quit. The app may still ask about unsaved work.
            for r in running { _ = quit ? r.terminate() : r.hide() }
            return .done("\(app.name) · " + (quit ? L("beendet", "quit") : L("ausgeblendet", "hidden")))
        case "open_url":
            var s = a["url"].string ?? ""
            if !s.contains("://") { s = "https://" + s }
            guard let u = URL(string: s) ?? s.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap(URL.init(string:)), ["https", "http"].contains(u.scheme), let h = u.host(), u.user == nil else {
                throw SkyError("A full web address is required", .invalid)
            }
            guard NSWorkspace.shared.open(u) else { throw SkyError(L("Der Browser ließ sich nicht öffnen.", "The browser could not be opened.")) }
            return .done(h.hasPrefix("www.") ? String(h.dropFirst(4)) : h)
        case "volume", "volume_change":
            guard let v = a["value"].int, (-100...100).contains(v) else { throw SkyError("value is required", .invalid) }
            let goal = a["action"].string == "volume" ? v : (Volume.percent ?? 0) + v
            guard Volume.set(goal) else { throw SkyError(L("Dieser Audioausgang regelt seine Lautstärke selbst.", "This audio output controls its own volume.")) }
            if goal > 0 { _ = Volume.mute(false) }
            return .done(L("Lautstärke", "Volume") + " \(max(0, min(100, goal))) %")
        case "mute", "unmute":
            let on = a["action"].string == "mute"
            guard Volume.mute(on) else { throw SkyError(L("Dieser Ausgang lässt sich nicht stummschalten.", "This output cannot be muted.")) }
            return .done(on ? L("Stumm", "Muted") : L("Ton an", "Sound on"))
        case "copy":
            guard let t = a["text"].string, !t.isEmpty else { throw SkyError("text is required", .invalid) }
            await MainActor.run { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(t, forType: .string) }
            return .done(L("Kopiert", "Copied"))
        case "read_clipboard":
            let (t, picture, hidden) = await MainActor.run { (NSPasteboard.general.string(forType: .string), NSPasteboard.general.canReadObject(forClasses: [NSImage.self]), NSPasteboard.general.types?.contains { $0.rawValue.contains("ConcealedType") } ?? false) }
            if hidden { throw SkyError(L("Die Zwischenablage ist als vertraulich markiert.", "The clipboard is marked confidential."), .declined) }
            return ToolOutput(t.map { $0.clipped(6000) } ?? (picture ? "The clipboard holds a picture. Look at it with picture see of=clipboard." : "The clipboard has no text."))
        case "info": return ToolOutput(Self.info())
        case "window": return try await MainActor.run { try Self.arrange(a["place"].string ?? "full", x.app) }
        default: throw SkyError("Unknown action", .invalid)
        }
    }
    static func info() -> String {
        var s = ["Time \(Date().formatted(date: .complete, time: .shortened))", "volume \(Volume.percent.map { "\($0)%" } ?? "n/a")"]
        if let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] {
            for p in list { if let d = IOPSGetPowerSourceDescription(blob, p)?.takeUnretainedValue() as? [String: Any], let c = d[kIOPSCurrentCapacityKey] as? Int { s.append("battery \(c)%\(d[kIOPSIsChargingKey] as? Bool == true ? " charging" : "")") } }
        }
        if let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage { s.append("free disk \(v / 1_000_000_000) GB") }
        return s.joined(separator: ", ")
    }
    @MainActor static func arrange(_ place: String, _ app: FrontApp) throws -> ToolOutput {
        guard AXIsProcessTrusted() else { throw SkyError(L("Dafür braucht OpenSky die Bedienungshilfen unter Datenschutz & Sicherheit.", "This needs Accessibility under Privacy & Security."), .auth) }
        let root = AXUIElementCreateApplication(app.pid)
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(root, kAXFocusedWindowAttribute as CFString, &ref) == .success, let ref else { throw SkyError(L("Kein Fenster offen.", "No window is open.")) }
        let w = ref as! AXUIElement
        if place == "minimize" { AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanTrue); return .done(L("Minimiert", "Minimised")) }
        var p: CFTypeRef?, s: CFTypeRef?, origin = CGPoint.zero, size = CGSize.zero
        AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &p); AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &s)
        if let p { AXValueGetValue(p as! AXValue, .cgPoint, &origin) }
        if let s { AXValueGetValue(s as! AXValue, .cgSize, &size) }
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let mid = CGPoint(x: origin.x + size.width / 2, y: top - origin.y - size.height / 2)
        let screens = NSScreen.screens
        var i = screens.firstIndex { $0.frame.contains(mid) } ?? 0
        if place == "next_screen" { i = (i + 1) % max(1, screens.count) }
        guard screens.indices.contains(i) else { throw SkyError("No screen") }
        var f = screens[i].visibleFrame
        switch place {
        case "left": f.size.width /= 2
        case "right": f.size.width /= 2; f.origin.x += f.width
        case "top": f.size.height /= 2; f.origin.y += f.height
        case "bottom": f.size.height /= 2
        case "center", "next_screen": let n = CGSize(width: min(size.width, f.width), height: min(size.height, f.height)); f = CGRect(x: f.midX - n.width / 2, y: f.midY - n.height / 2, width: n.width, height: n.height)
        default: break
        }
        var o = CGPoint(x: f.minX, y: top - f.maxY), z = f.size
        // Position, size, position: the size may be limited by the old screen first.
        for _ in 0..<2 {
            AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &o)!)
            AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &z)!)
        }
        return .done(app.name)
    }
}
