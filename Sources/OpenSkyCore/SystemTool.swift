// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import CoreWLAN
import Foundation
import IOBluetooth

/// What `SystemTool` switches. Tests replace it, so they never touch the real Mac.
public protocol SystemSwitches: Sendable {
    /// nil means that this Mac cannot tell or does not have it.
    func isOn(_ item: SystemTool.Item) async -> Bool?
    func turn(_ item: SystemTool.Item, _ on: Bool) async -> Bool
    func brightness() async -> Int?
    func setBrightness(_ percent: Int) async -> Bool
    func devices() async -> [SystemTool.Device]
    func connect(_ device: SystemTool.Device, _ on: Bool) async -> Bool
    func open(_ page: String) async -> Bool
}

/// The Mac's own switches. One call instead of a walk through System Settings.
public struct SystemTool: Tool {
    public enum Item: String, Sendable, CaseIterable { case bluetooth, wifi, dark_mode, night_shift
        var title: String { switch self { case .bluetooth: "Bluetooth"; case .wifi: L("WLAN", "Wi-Fi"); case .dark_mode: L("Dunkelmodus", "Dark mode"); case .night_shift: "Night Shift" } }
    }
    public struct Device: Sendable, Equatable {
        public var name: String, address: String, connected: Bool, input: Bool
        public init(name: String, address: String, connected: Bool, input: Bool = false) { self.name = name; self.address = address; self.connected = connected; self.input = input }
    }
    static let pages: [String: String] = [
        "bluetooth": "com.apple.BluetoothSettings", "wifi": "com.apple.wifi-settings-extension", "network": "com.apple.Network-Settings.extension", "vpn": "com.apple.NetworkExtensionSettingsUI.NESettingsUIExtension",
        "sound": "com.apple.Sound-Settings.extension", "displays": "com.apple.Displays-Settings.extension", "appearance": "com.apple.Appearance-Settings.extension", "wallpaper": "com.apple.Wallpaper-Settings.extension",
        "battery": "com.apple.Battery-Settings.extension", "keyboard": "com.apple.Keyboard-Settings.extension", "mouse": "com.apple.Mouse-Settings.extension", "trackpad": "com.apple.Trackpad-Settings.extension",
        "notifications": "com.apple.Notifications-Settings.extension", "focus": "com.apple.Focus-Settings.extension", "control_center": "com.apple.ControlCenter-Settings.extension", "desktop_dock": "com.apple.Desktop-Settings.extension",
        "general": "com.apple.systempreferences.GeneralSettings", "about": "com.apple.SystemProfiler.AboutExtension", "software_update": "com.apple.Software-Update-Settings.extension", "storage": "com.apple.settings.Storage",
        "language": "com.apple.Localization-Settings.extension", "date_time": "com.apple.Date-Time-Settings.extension", "sharing": "com.apple.Sharing-Settings.extension", "login_items": "com.apple.LoginItems-Settings.extension",
        "accessibility": "com.apple.Accessibility-Settings.extension", "privacy": "com.apple.settings.PrivacySecurity.extension", "lock_screen": "com.apple.Lock-Screen-Settings.extension", "printers": "com.apple.Print-Scan-Settings.extension",
        "siri": "com.apple.Siri-Settings.extension", "spotlight": "com.apple.Spotlight-Settings.extension", "airdrop": "com.apple.AirDrop-Handoff-Settings.extension", "users": "com.apple.Users-Groups-Settings.extension",
        "screen_time": "com.apple.Screen-Time-Settings.extension", "time_machine": "com.apple.Time-Machine-Settings.extension",
    ]
    let mac: any SystemSwitches
    public init(_ m: any SystemSwitches = MacSwitches()) { mac = m }
    public let name = "settings"
    public let summary = "This Mac's own switches, done directly and at once: set turns bluetooth, wifi, dark_mode or night_shift on or off, brightness sets the display (value percent, or change in signed points), connect and disconnect a paired Bluetooth device such as headphones, status reads all of it. This is about macOS itself: \"hier\" or \"auf dieser Seite\" means the app in front, use screen for that. open shows one page of System Settings; use it for a setting that is not listed here, then go on with screen."
    public var parameters: JSON {
        Schema.object([
            "action": Schema.choice(["set", "brightness", "connect", "disconnect", "status", "open"]),
            "item": Schema.choice(Item.allCases.map(\.rawValue)), "on": ["type": "boolean"], "value": Schema.number("percent"), "change": Schema.number("signed points"),
            "device": Schema.text(), "page": Schema.choice(Self.pages.keys.sorted()), "more": moreField,
        ], ["action"])
    }
    public func repeatable(_ a: JSON) -> Bool { ["set", "brightness", "connect", "disconnect"].contains(a["action"].string ?? "") && a["change"].int == nil && a["more"].bool != true }

    public func risk(_ a: JSON) async -> Risk {
        guard a["action"].string == "set", a["on"].bool == false else { return .routine }
        if a["item"].string == "wifi" { return .confirm(L("WLAN ausschalten\nOhne Internet verstehe ich danach kaum noch Aufträge.", "Turn Wi-Fi off\nWithout internet I can hardly follow requests.")) }
        if a["item"].string == "bluetooth" {
            // Someone whose keyboard or mouse goes dark cannot easily undo it.
            let hands = await mac.devices().filter { $0.connected && $0.input }.map(\.name)
            if !hands.isEmpty { return .confirm(L("Bluetooth ausschalten\nDas trennt auch: ", "Turn Bluetooth off\nThis also disconnects: ") + hands.joined(separator: ", ")) }
        }
        return .routine
    }

    public func run(_ a: JSON, _ x: ToolContext) async throws -> ToolOutput {
        switch a["action"].string {
        case "set":
            guard let item = a["item"].string.flatMap(Item.init), let on = a["on"].bool else { throw SkyError("item and on are required", .invalid) }
            let said = "\(item.title) \(on ? L("an", "on") : L("aus", "off"))"
            guard let was = await mac.isOn(item) else { throw SkyError("\(item.title) cannot be switched directly here. Open its page and use screen.", .invalid) }
            if was == on { return .done(said) }
            _ = await mac.turn(item, on)
            // The radio needs a moment. Only the state that is read back counts.
            for i in 0..<40 {
                if await mac.isOn(item) == on { return .done(said) }
                try await Task.sleep(for: .milliseconds(i < 10 ? 50 : 100))
            }
            throw SkyError("\(item.title) did not change. Open its page and use screen.", .invalid)
        case "brightness":
            guard let now = await mac.brightness() else { throw SkyError(L("Dieser Bildschirm regelt seine Helligkeit selbst.", "This display controls its own brightness.")) }
            guard let goal = a["value"].int ?? a["change"].int.map({ now + $0 }) else { throw SkyError("value or change is required", .invalid) }
            let p = max(0, min(100, goal))
            guard await mac.setBrightness(p) else { throw SkyError(L("Die Helligkeit ließ sich nicht ändern.", "The brightness could not be changed.")) }
            return .done(L("Helligkeit", "Brightness") + " \(p) %")
        case "connect", "disconnect":
            let on = a["action"].string == "connect", all = await mac.devices(), want = (a["device"].string ?? "").folded
            let hits = all.filter { $0.name.folded == want }.isEmpty ? all.filter { !want.isEmpty && ($0.name.folded.contains(want) || want.contains($0.name.folded)) } : all.filter { $0.name.folded == want }
            guard hits.count == 1, let d = hits.first else {
                throw SkyError(all.isEmpty ? L("Es ist kein Bluetooth-Gerät gekoppelt.", "No Bluetooth device is paired.") : "Which device? Paired: " + all.map(\.name).joined(separator: ", "), all.isEmpty ? .message : .ambiguous)
            }
            if d.connected == on { return .done("\(d.name) · " + (on ? L("verbunden", "connected") : L("getrennt", "disconnected"))) }
            guard await mac.connect(d, on) else { throw SkyError(L("\(d.name) antwortet nicht.", "\(d.name) does not respond.")) }
            return .done("\(d.name) · " + (on ? L("verbunden", "connected") : L("getrennt", "disconnected")))
        case "status":
            var s: [String] = []
            for i in Item.allCases { s.append("\(i.rawValue) \(await mac.isOn(i).map { $0 ? "on" : "off" } ?? "unknown")") }
            if let b = await mac.brightness() { s.append("brightness \(b)%") }
            let d = await mac.devices()
            if !d.isEmpty { s.append("paired: " + d.map { $0.name + ($0.connected ? " (connected)" : "") }.joined(separator: ", ")) }
            return ToolOutput(s.joined(separator: ", "))
        case "open":
            // Without a page the start of System Settings opens.
            guard let id = a["page"].string.map({ Self.pages[$0] }) ?? "" else { throw SkyError("unknown page", .invalid) }
            guard await mac.open(id) else { throw SkyError(L("Die Systemeinstellungen ließen sich nicht öffnen.", "System Settings could not be opened.")) }
            return .done(L("Systemeinstellungen", "System Settings"))
        default: throw SkyError("Unknown action", .invalid)
        }
    }
}

/// Bluetooth power, appearance, Night Shift and brightness have no public interface. The functions are looked up by name,
/// so a system without them only loses that switch.
public actor MacSwitches: SystemSwitches {
    public init() {}
    private var libraries: [String: UnsafeMutableRawPointer] = [:]
    private func function(_ library: String, _ name: String) -> UnsafeMutableRawPointer? {
        if libraries[library] == nil { libraries[library] = dlopen(library, RTLD_LAZY) }
        return libraries[library].flatMap { dlsym($0, name) }
    }
    private static let bluetooth = "/System/Library/Frameworks/IOBluetooth.framework/IOBluetooth", sky = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
    private static let displays = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", night = "/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness"
    /// macOS ends a program that touches Bluetooth without explaining why in its Info.plist.
    private static let mayUseBluetooth = Bundle.main.object(forInfoDictionaryKey: "NSBluetoothAlwaysUsageDescription") != nil

    public func isOn(_ item: SystemTool.Item) -> Bool? {
        switch item {
        case .bluetooth:
            guard Self.mayUseBluetooth, let f = function(Self.bluetooth, "IOBluetoothPreferenceGetControllerPowerState") else { return nil }
            return unsafeBitCast(f, to: (@convention(c) () -> Int32).self)() != 0
        case .wifi: return CWWiFiClient.shared().interface()?.powerOn()
        case .dark_mode:
            guard let f = function(Self.sky, "SLSGetAppearanceThemeLegacy") else { return nil }
            return unsafeBitCast(f, to: (@convention(c) () -> Bool).self)()
        case .night_shift:
            guard let c = nightClient(), let m = class_getInstanceMethod(type(of: c), NSSelectorFromString("getBlueLightStatus:")) else { return nil }
            // The second byte of the status says whether it is switched on.
            var raw = [UInt8](repeating: 0, count: 256)
            let ok = unsafeBitCast(method_getImplementation(m), to: (@convention(c) (NSObject, Selector, UnsafeMutableRawPointer) -> Bool).self)(c, method_getName(m), &raw)
            return ok ? raw[1] != 0 : nil
        }
    }
    public func turn(_ item: SystemTool.Item, _ on: Bool) -> Bool {
        switch item {
        case .bluetooth:
            guard Self.mayUseBluetooth, let f = function(Self.bluetooth, "IOBluetoothPreferenceSetControllerPowerState") else { return false }
            unsafeBitCast(f, to: (@convention(c) (Int32) -> Void).self)(on ? 1 : 0)
            return true
        case .wifi: return (try? CWWiFiClient.shared().interface()?.setPower(on)) != nil
        case .dark_mode:
            guard let f = function(Self.sky, "SLSSetAppearanceThemeLegacy") else { return false }
            unsafeBitCast(f, to: (@convention(c) (Bool) -> Void).self)(on)
            return true
        case .night_shift:
            guard let c = nightClient(), let m = class_getInstanceMethod(type(of: c), NSSelectorFromString("setEnabled:")) else { return false }
            return unsafeBitCast(method_getImplementation(m), to: (@convention(c) (NSObject, Selector, Bool) -> Bool).self)(c, method_getName(m), on)
        }
    }
    private var client: NSObject?
    private func nightClient() -> NSObject? {
        if client == nil { _ = function(Self.night, "x"); client = (NSClassFromString("CBBlueLightClient") as? NSObject.Type)?.init() }
        return client
    }

    private func adjustable() -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 8), n: UInt32 = 0
        guard CGGetOnlineDisplayList(8, &ids, &n) == .success, let f = function(Self.displays, "DisplayServicesCanChangeBrightness") else { return [] }
        let can = unsafeBitCast(f, to: (@convention(c) (UInt32) -> Bool).self)
        return ids.prefix(Int(n)).filter { can($0) }
    }
    public func brightness() -> Int? {
        guard let d = adjustable().first, let f = function(Self.displays, "DisplayServicesGetBrightness") else { return nil }
        var v: Float = 0
        return unsafeBitCast(f, to: (@convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32).self)(d, &v) == 0 ? Int((v * 100).rounded()) : nil
    }
    public func setBrightness(_ percent: Int) -> Bool {
        guard let f = function(Self.displays, "DisplayServicesSetBrightness") else { return false }
        let set = unsafeBitCast(f, to: (@convention(c) (UInt32, Float) -> Int32).self), all = adjustable()
        return !all.isEmpty && all.map { set($0, Float(percent) / 100) }.allSatisfy { $0 == 0 }
    }

    public func devices() async -> [SystemTool.Device] {
        guard Self.mayUseBluetooth else { return [] }
        return await MainActor.run {
            (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []).compactMap { d in
                // Major class 5 covers keyboards, mice and trackpads.
                d.name.map { .init(name: $0, address: d.addressString ?? "", connected: d.isConnected(), input: d.deviceClassMajor == 5) }
            }
        }
    }
    public func connect(_ device: SystemTool.Device, _ on: Bool) async -> Bool {
        let address = device.address
        // Opening a connection waits for the device, so it must not hold up anything else.
        return await Task.detached {
            guard let d = IOBluetoothDevice(addressString: address) else { return false }
            _ = on ? d.openConnection() : d.closeConnection()
            for _ in 0..<30 { if d.isConnected() == on { return true }; try? await Task.sleep(for: .milliseconds(100)) }
            return false
        }.value
    }
    public func open(_ page: String) async -> Bool {
        guard let u = URL(string: "x-apple.systempreferences:" + page) else { return false }
        let c = NSWorkspace.OpenConfiguration(); c.activates = true
        guard let app = try? await NSWorkspace.shared.open(u, configuration: c) else { return false }
        let pid = app.processIdentifier
        for _ in 0..<60 where NSWorkspace.shared.frontmostApplication?.processIdentifier != pid { try? await Task.sleep(for: .milliseconds(25)) }
        return true
    }
}
