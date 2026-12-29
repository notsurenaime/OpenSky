// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import Carbon.HIToolbox

/// A global shortcut that needs no permission. Reports press and release, so holding works as push to talk.
@MainActor final class Hotkey {
    struct Combo: Codable, Equatable {
        var key: UInt32, mods: UInt32, label: String
        static let standard = Combo(key: UInt32(kVK_Space), mods: UInt32(controlKey | optionKey), label: "⌃⌥ Space")
    }
    static var combo: Combo {
        get { UserDefaults.standard.data(forKey: "hotkey").flatMap { try? JSONDecoder().decode(Combo.self, from: $0) } ?? .standard }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "hotkey") }
    }
    let id: UInt32
    init(id: UInt32 = 1) { self.id = id }
    static let work = Combo(key: UInt32(kVK_Space), mods: UInt32(controlKey | optionKey | shiftKey), label: "⌃⌥⇧ Space")
    var onPress: () -> Void = {}, onRelease: () -> Void = {}
    private var ref: EventHotKeyRef?, handler: EventHandlerRef?
    /// Returns false when another app already owns the shortcut.
    @discardableResult func register(_ override: Combo? = nil) -> Bool {
        if let ref { UnregisterEventHotKey(ref); self.ref = nil }
        if handler == nil {
            var types = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)), EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
            InstallEventHandler(GetApplicationEventTarget(), { _, e, me in
                let down = GetEventKind(e) == UInt32(kEventHotKeyPressed), h = Unmanaged<Hotkey>.fromOpaque(me!).takeUnretainedValue()
                var key = EventHotKeyID()
                guard GetEventParameter(e,EventParamName(kEventParamDirectObject),EventParamType(typeEventHotKeyID),nil,MemoryLayout<EventHotKeyID>.size,nil,&key) == noErr,
                      key.signature == 0x534B5920, MainActor.assumeIsolated({ h.id == key.id }) else { return OSStatus(eventNotHandledErr) }
                MainActor.assumeIsolated { down ? h.onPress() : h.onRelease() }
                return noErr
            }, 2, &types, Unmanaged.passUnretained(self).toOpaque(), &handler)
        }
        let c = override ?? Self.combo
        return RegisterEventHotKey(c.key, c.mods, EventHotKeyID(signature: 0x534B5920, id: id), GetApplicationEventTarget(), 0, &ref) == noErr
    }
    static func combo(from e: NSEvent) -> Combo? {
        let f = e.modifierFlags.intersection([.command, .option, .control, .shift])
        guard !f.intersection([.command, .option, .control]).isEmpty else { return nil }
        var m = 0, l = ""
        if f.contains(.control) { m |= controlKey; l += "⌃" }; if f.contains(.option) { m |= optionKey; l += "⌥" }
        if f.contains(.shift) { m |= shiftKey; l += "⇧" }; if f.contains(.command) { m |= cmdKey; l += "⌘" }
        let name = e.keyCode == UInt16(kVK_Space) ? "Space" : (e.charactersIgnoringModifiers ?? "").uppercased()
        return Combo(key: UInt32(e.keyCode), mods: UInt32(m), label: l + " " + name)
    }
}
