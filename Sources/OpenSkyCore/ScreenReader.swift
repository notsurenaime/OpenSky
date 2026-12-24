// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import ApplicationServices
import Foundation

struct Element: @unchecked Sendable { let ax: AXUIElement }

/// Reads and operates the frontmost window through the accessibility API. No screenshots, no helper processes.
public actor ScreenReader {
    private var refs: [Int: Element] = [:]
    private var prepared: Set<pid_t> = []
    public init() {}
    public static var trusted: Bool { AXIsProcessTrusted() }

    private func attribute<T>(_ e: AXUIElement, _ name: String) -> T? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v as? T : nil
    }
    private static let names = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXPositionAttribute,
                                kAXSizeAttribute, kAXEnabledAttribute, kAXFocusedAttribute, kAXChildrenAttribute, kAXSelectedAttribute, "AXPlaceholderValue", kAXHelpAttribute, "AXVisibleChildren", kAXTitleUIElementAttribute] as [String]

    static func role(_ r: String, _ sub: String) -> String? {
        switch r {
        case "AXButton": sub == "AXSwitch" || sub == "AXToggle" ? "switch" : "button"
        case "AXLink": "link"
        case "AXTextField": sub == "AXSearchField" ? "search" : "field"
        case "AXTextArea": "textarea"
        case "AXComboBox": "combo"
        case "AXCheckBox": sub == "AXSwitch" ? "switch" : "checkbox"
        case "AXRadioButton": sub == "AXTabButton" ? "tab" : "radio"
        case "AXPopUpButton", "AXMenuButton": "menu"
        case "AXMenuItem", "AXMenuBarItem": "menuitem"
        case "AXSlider": "slider"
        case "AXStaticText": "text"
        case "AXHeading": "heading"
        case "AXRow", "AXCell": "row"
        case "AXImage": "image"
        case "AXDisclosureTriangle": "disclosure"
        default: nil
        }
    }

    public func snapshot(pid: pid_t, app: String) throws -> UISnapshot {
        guard Self.trusted else {
            throw SkyError(L("Erlaube OpenSky die Bedienungshilfen unter Datenschutz & Sicherheit, damit es Fenster sehen und bedienen kann.", "Allow OpenSky under Privacy & Security → Accessibility so it can see and operate windows."), .auth)
        }
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.6)
        if prepared.insert(pid).inserted {
            // Chromium and Electron build their tree only when asked.
            AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
        guard let window: AXUIElement = attribute(root, kAXFocusedWindowAttribute) ?? attribute(root, kAXMainWindowAttribute) ?? (attribute(root, kAXWindowsAttribute) as [AXUIElement]?)?.first else {
            throw SkyError(L("\(app) hat gerade kein offenes Fenster.", "\(app) has no open window."))
        }
        refs = [:]
        var nodes: [UINode] = [], url = "", next = 1
        let title: String = attribute(window, kAXTitleAttribute) ?? ""
        var bounds = CGRect.zero
        if let p: AnyObject = attribute(window, kAXPositionAttribute), let s: AnyObject = attribute(window, kAXSizeAttribute) { bounds = Self.rect(p, s) }
        let deadline = Date().addingTimeInterval(1.4)
        var stack: [(AXUIElement, Bool, CGRect, Int)] = [(window, false, bounds, 0)], visited = 0
        while let (e, page, clip, depth) = stack.popLast(), visited < 3500, nodes.count < 700, Date() < deadline {
            visited += 1
            var raw: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(e, Self.names as CFArray, AXCopyMultipleAttributeOptions(), &raw) == .success, let v = raw as? [AnyObject], v.count == Self.names.count else { continue }
            func str(_ i: Int) -> String { ((v[i] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
            let r = str(0), sub = str(1), frame = Self.rect(v[5], v[6])
            var area = clip
            if frame.width > 0, frame.height > 0 {
                if ["AXScrollArea", "AXWebArea", "AXWindow", "AXSheet"].contains(r) { area = r == "AXWebArea" ? clip : clip.intersection(frame); if area.isNull { continue } }
            }
            let inPage = page || r == "AXWebArea"
            if r == "AXWebArea", url.isEmpty { url = (attribute(e, "AXURL") as URL?)?.absoluteString ?? "" }
            var leaf = false
            if let role = Self.role(r, sub), frame.width > 1, frame.height > 1, clip.isEmpty || clip.intersects(frame), clip.isEmpty || clip.contains(CGPoint(x: frame.midX, y: frame.midY)) {
                let secure = sub == "AXSecureTextField"
                let isField = UINode.fields.contains(role)
                let text = v[4] as? String ?? ""
                let number = (v[4] as? NSNumber)?.doubleValue
                var label = [str(2), str(3)].first { !$0.isEmpty } ?? ""
                if label.isEmpty, CFGetTypeID(v[14]) == AXUIElementGetTypeID() {
                    let t = v[14] as! AXUIElement
                    label = attribute(t, kAXValueAttribute) ?? attribute(t, kAXTitleAttribute) ?? ""
                }
                if label.isEmpty { label = [str(11), str(12)].first { !$0.isEmpty } ?? "" }
                if label.isEmpty, !isField, !secure { label = text }
                if label.isEmpty, ["button", "link", "row", "menuitem", "tab", "radio", "heading"].contains(role) { label = innerText(e, 0) }
                var acts: Set<String> = []
                if !["text", "heading", "image"].contains(role) || inPage {
                    var n: CFArray?
                    if AXUIElementCopyActionNames(e, &n) == .success, let n = n as? [String] {
                        if n.contains(kAXPressAction) { acts.insert("press") }
                        if n.contains(kAXShowMenuAction), role == "menu" { acts.insert("press") }
                    }
                    if ["button", "link", "row", "tab", "menuitem", "checkbox", "radio", "switch", "menu"].contains(role) || isField { acts.insert("click") }
                }
                if ["text", "heading"].contains(role) { acts = [] }
                if role == "image", label.isEmpty || acts.isEmpty { acts = [] }
                if !(label.isEmpty && !isField && acts.isEmpty) && !(role == "image" && acts.isEmpty) && !(role == "row" && label.isEmpty) {
                    let toggles = ["checkbox", "radio", "switch"].contains(role)
                    nodes.append(UINode(id: next, role: role, label: label.replacingOccurrences(of: "\n", with: " "),
                                        value: secure ? "" : isField ? text : role == "slider" ? number.map { String($0) } ?? "" : "", frame: frame, actions: acts,
                                        enabled: (v[7] as? Bool) ?? true, focused: (v[8] as? Bool) ?? false, secure: secure,
                                        selected: toggles ? (number ?? 0) > 0 : (v[10] as? Bool) ?? false, page: inPage))
                    refs[next] = Element(ax: e)
                    next += 1
                    leaf = ["button", "link", "text", "menu", "tab", "checkbox", "radio", "switch"].contains(role) && !(role == "link" && label.isEmpty)
                }
            }
            if leaf || depth > 60 { continue }
            let kids = (v[13] as? [AXUIElement]).flatMap { $0.isEmpty ? nil : $0 } ?? (v[9] as? [AXUIElement]) ?? []
            for k in kids.prefix(400).reversed() { stack.append((k, inPage, area, depth + 1)) }
        }
        return UISnapshot(app: app, window: title, url: url, nodes: nodes)
    }
    private func innerText(_ e: AXUIElement, _ depth: Int) -> String {
        guard depth < 5, let kids: [AXUIElement] = attribute(e, kAXChildrenAttribute) else { return "" }
        var parts: [String] = []
        for k in kids.prefix(8) {
            let t: String = attribute(k, kAXValueAttribute) ?? attribute(k, kAXTitleAttribute) ?? attribute(k, kAXDescriptionAttribute) ?? ""
            let s = t.isEmpty ? innerText(k, depth + 1) : t
            if !s.isEmpty { parts.append(s) }
            if parts.joined().count > 140 { break }
        }
        return parts.joined(separator: " ").clipped(160)
    }
    private static func rect(_ p: AnyObject, _ s: AnyObject) -> CGRect {
        var point = CGPoint.zero, size = CGSize.zero
        guard CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return .zero }
        AXValueGetValue(p as! AXValue, .cgPoint, &point)
        AXValueGetValue(s as! AXValue, .cgSize, &size)
        return CGRect(origin: point, size: size)
    }

    // MARK: Acting

    func press(_ id: Int) -> Bool { refs[id].map { AXUIElementPerformAction($0.ax, kAXPressAction as CFString) == .success } ?? false }
    func focus(_ id: Int) -> Bool { refs[id].map { AXUIElementSetAttributeValue($0.ax, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success } ?? false }
    func setValue(_ id: Int, _ text: String) -> Bool {
        guard let e = refs[id]?.ax else { return false }
        var ok = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(e, kAXValueAttribute as CFString, &ok) == .success, ok.boolValue,
              AXUIElementSetAttributeValue(e, kAXValueAttribute as CFString, text as CFString) == .success else { return false }
        return (attribute(e, kAXValueAttribute) as String?) == text
    }
    func scrollIntoView(_ id: Int) { if let e = refs[id]?.ax { AXUIElementPerformAction(e, "AXScrollToVisible" as CFString) } }
}

/// Synthetic input. Only called after every check in `ScreenTool` has passed.
enum Input {
    static func click(_ p: CGPoint) {
        let s = CGEventSource(stateID: .combinedSessionState)
        for t in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
            let e = CGEvent(mouseEventSource: s, mouseType: t, mouseCursorPosition: p, mouseButton: .left)
            e?.setIntegerValueField(.eventSourceUserData, value: marker)
            if t != .mouseMoved { e?.setIntegerValueField(.mouseEventClickState, value: 1) }
            e?.post(tap: .cghidEventTap)
            usleep(12_000)
        }
    }
    static let marker: Int64 = 0x4F53
    static func type(_ text: String) {
        let s = CGEventSource(stateID: .combinedSessionState)
        var units = Array(text.utf16)[...]
        while !units.isEmpty {
            var n = min(18, units.count)
            if n < units.count, UTF16.isLeadSurrogate(units[units.startIndex + n - 1]) { n -= 1 }
            let chunk = Array(units.prefix(n))
            units = units.dropFirst(n)
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: s, virtualKey: 0, keyDown: down)
                e?.flags = []
                e?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                e?.setIntegerValueField(.eventSourceUserData, value: marker)
                e?.post(tap: .cghidEventTap)
            }
            usleep(4_000)
        }
    }
    static let codes: [String: CGKeyCode] = ["enter": 36, "return": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51, "escape": 53, "left": 123, "right": 124, "down": 125, "up": 126,
        "pageup": 116, "pagedown": 121, "home": 115, "end": 119, "plus": 24, "minus": 27, "0": 29, "1": 18, "2": 19, "3": 20, "4": 21, "5": 23, "6": 22, "7": 26, "8": 28, "9": 25, ",": 43, "[": 33, "]": 30,
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46]
    static func normalize(_ combo: String) -> String? {
        let alias = ["command": "cmd", "control": "ctrl", "option": "alt", "return": "enter", "esc": "escape", "⌘": "cmd"]
        let p = combo.lowercased().replacingOccurrences(of: " ", with: "").split(separator: "+").map { alias[String($0)] ?? String($0) }
        guard let k = p.last, codes[k] != nil, p.dropLast().allSatisfy({ ["cmd", "ctrl", "alt", "shift"].contains($0) }) else { return nil }
        return (["cmd", "ctrl", "alt", "shift"].filter { p.dropLast().contains($0) } + [k]).joined(separator: "+")
    }
    static func key(_ combo: String) {
        let p = combo.split(separator: "+").map(String.init)
        guard let k = p.last, let code = codes[k] else { return }
        var f: CGEventFlags = []
        for m in p.dropLast() { f.insert(m == "cmd" ? .maskCommand : m == "ctrl" ? .maskControl : m == "alt" ? .maskAlternate : .maskShift) }
        let s = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: s, virtualKey: code, keyDown: down)
            e?.flags = f
            e?.setIntegerValueField(.eventSourceUserData, value: marker)
            e?.post(tap: .cghidEventTap)
            usleep(8_000)
        }
    }
    static func scroll(_ p: CGPoint, _ lines: Int32) {
        let e = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0)
        e?.location = p
        e?.setIntegerValueField(.eventSourceUserData, value: marker)
        e?.post(tap: .cghidEventTap)
    }
}
