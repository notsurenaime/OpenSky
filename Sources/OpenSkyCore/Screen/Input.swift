// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import Carbon.HIToolbox
import Foundation

/// Finds the physical key that produces a character on the active keyboard layout.
/// Key codes describe positions, so ⌘Z on a German keyboard is a different key than on an American one.
struct KeyMap: Sendable, Equatable {
    struct Key: Sendable, Equatable { var code: CGKeyCode, shift: Bool }
    private var plain: [Character: Key] = [:], command: [Character: Key] = [:]

    /// Keys whose position is the same everywhere.
    static let fixed: [String: CGKeyCode] = ["enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51, "escape": 53, "left": 123, "right": 124, "down": 125, "up": 126,
                                             "pageup": 116, "pagedown": 121, "home": 115, "end": 119, "f5": 96]
    static let signs: [String: Character] = ["plus": "+", "minus": "-"]
    static func character(_ name: String) -> Character? { signs[name] ?? (name.count == 1 ? name.first : nil) }

    init(_ layout: UnsafePointer<UCKeyboardLayout>) {
        func read(_ code: UInt16, _ state: Int) -> Character? {
            var dead: UInt32 = 0, n = 0, u = [UniChar](repeating: 0, count: 4)
            guard UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), UInt32(state >> 8), UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &n, &u) == noErr, n == 1 else { return nil }
            return String(utf16CodeUnits: u, count: n).lowercased().first
        }
        for shift in [false, true] {
            let s = shift ? shiftKey : 0
            for code in UInt16(0)..<51 where ![36, 48, 49].contains(code) {
                if let c = read(code, s), plain[c] == nil { plain[c] = Key(code: code, shift: shift) }
                if let c = read(code, cmdKey | s), command[c] == nil { command[c] = Key(code: code, shift: shift) }
            }
        }
    }
    /// Text Input Sources may only be asked on the main thread.
    @MainActor static func current() -> KeyMap? {
        for source in [TISCopyCurrentKeyboardLayoutInputSource(), TISCopyCurrentASCIICapableKeyboardLayoutInputSource()] {
            // The second one covers layouts without Latin letters.
            if let s = source?.takeRetainedValue(), let m = make(s), m.find("z", command: true) != nil { return m }
        }
        return nil
    }
    @MainActor static func named(_ id: String) -> KeyMap? {
        let list = TISCreateInputSourceList([kTISPropertyInputSourceID as String: id] as CFDictionary, true)?.takeRetainedValue() as? [TISInputSource]
        return list?.first.flatMap(make)
    }
    @MainActor private static func make(_ s: TISInputSource) -> KeyMap? {
        guard let p = TISGetInputSourceProperty(s, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(p).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return nil }
        return bytes.withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { KeyMap($0) }
    }
    func find(_ c: Character, command cmd: Bool) -> Key? { (cmd ? command[c] : nil) ?? plain[c] }

    /// The key and modifiers for a combination like "cmd+z". `nil` if this keyboard cannot produce it.
    func resolve(_ combo: String) -> (CGKeyCode, CGEventFlags)? {
        let p = combo.split(separator: "+").map(String.init)
        guard let k = p.last else { return nil }
        var f: CGEventFlags = []
        for m in p.dropLast() { f.insert(m == "cmd" ? .maskCommand : m == "ctrl" ? .maskControl : m == "alt" ? .maskAlternate : .maskShift) }
        if let code = Self.fixed[k] { return (code, f) }
        guard let c = Self.character(k) else { return nil }
        if let key = find(c, command: f.contains(.maskCommand)) { if key.shift { f.insert(.maskShift) }; return (key.code, f) }
        // Many keyboards need Option for brackets. The arrows go back and forward as well.
        if f == .maskCommand, c == "[" { return (123, f) }
        if f == .maskCommand, c == "]" { return (124, f) }
        return nil
    }
}

/// Synthetic input. Only called after every check in `ScreenTool` has passed.
enum Input {
    static let marker: Int64 = 0x4F53
    private static func source() -> CGEventSource? { CGEventSource(stateID: .combinedSessionState) }
    private static func post(_ e: CGEvent?) { e?.setIntegerValueField(.eventSourceUserData, value: marker); e?.post(tap: .cghidEventTap) }

    /// Borrows the mouse for a moment and puts it back. False if the person holds a button down.
    private static func borrow(_ p: CGPoint, _ act: (CGEventSource?) -> Void) -> Bool {
        guard !Task.isCancelled, !CGEventSource.buttonState(.hidSystemState, button: .left),
              !CGEventSource.buttonState(.hidSystemState, button: .right) else { return false }
        let s = source(), home = CGEvent(source: nil)?.location
        let move = CGEvent(mouseEventSource: s, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)
        move?.flags = []; post(move)
        usleep(12_000)
        guard !Task.isCancelled, let point = CGEvent(source: nil)?.location, hypot(point.x - p.x, point.y - p.y) < 3 else { return false }
        act(s)
        usleep(20_000)
        // Only if the person has not moved it themselves in the meantime.
        if let home, let now = CGEvent(source: nil)?.location, hypot(now.x - p.x, now.y - p.y) < 3 {
            let back = CGEvent(mouseEventSource: s, mouseType: .mouseMoved, mouseCursorPosition: home, mouseButton: .left)
            back?.flags = []; post(back)
        }
        return true
    }
    static func click(_ p: CGPoint, times: Int = 1, right: Bool = false) -> Bool {
        borrow(p) { s in
            for n in 1...times { for t in right ? [CGEventType.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp] {
                let e = CGEvent(mouseEventSource: s, mouseType: t, mouseCursorPosition: p, mouseButton: right ? .right : .left)
                e?.flags = []; e?.setIntegerValueField(.mouseEventClickState, value: Int64(n))
                post(e)
                usleep(12_000)
            } }
        }
    }
    static func scroll(_ p: CGPoint, _ lines: Int32) -> Bool {
        borrow(p) { _ in
            let e = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0)
            e?.location = p; e?.flags = []
            post(e)
        }
    }
    static func type(_ text: String) {
        for (i, line) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            // In chats a plain Return would send the message.
            if i > 0 { press(36, .maskShift) }
            write(String(line))
        }
    }
    private static func write(_ text: String) {
        let s = source()
        var units = Array(text.utf16)[...]
        while !units.isEmpty, !Task.isCancelled {
            var n = min(18, units.count)
            if n < units.count, UTF16.isLeadSurrogate(units[units.startIndex + n - 1]) { n -= 1 }
            let chunk = Array(units.prefix(n))
            units = units.dropFirst(n)
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: s, virtualKey: 0, keyDown: down)
                e?.flags = []
                e?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                post(e)
            }
            usleep(4_000)
        }
    }
    static func normalize(_ combo: String) -> String? {
        let alias = ["command": "cmd", "control": "ctrl", "option": "alt", "return": "enter", "esc": "escape", "⌘": "cmd", "-": "minus", "page_up": "pageup", "page_down": "pagedown"]
        let p = combo.lowercased().replacingOccurrences(of: " ", with: "").split(separator: "+").map { alias[String($0)] ?? String($0) }
        guard let k = p.last, KeyMap.fixed[k] != nil || KeyMap.character(k) != nil, p.dropLast().allSatisfy({ ["cmd", "ctrl", "alt", "shift"].contains($0) }) else { return nil }
        return (["cmd", "ctrl", "alt", "shift"].filter { p.dropLast().contains($0) } + [k]).joined(separator: "+")
    }
    static func key(_ combo: String) async -> Bool {
        guard let (code, flags) = await MainActor.run(body: { KeyMap.current() })?.resolve(combo) else { return false }
        press(code, flags)
        return true
    }
    private static func press(_ code: CGKeyCode, _ flags: CGEventFlags) {
        let s = source()
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: s, virtualKey: code, keyDown: down)
            e?.flags = flags
            post(e)
            usleep(8_000)
        }
    }
}
