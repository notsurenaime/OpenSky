// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import ApplicationServices
import Foundation

struct Element: @unchecked Sendable { let ax: AXUIElement }

/// Reads and operates the frontmost window through the accessibility API. No screenshots, no helper processes.
public actor ScreenReader {
    private var refs: [Int: Element] = [:]
    // AX messaging timeouts apply to individual elements, not the whole tree.
    private func bounded(_ e: AXUIElement, _ seconds: Float = 0.18) {
        AXUIElementSetMessagingTimeout(e, seconds)
    }
    private var prepared: Set<pid_t> = []
    private var windows: [(AXUIElement, Int)] = [], counted = 0
    private var commands: [[String]: Element] = [:]
    public init() {}
    public static var trusted: Bool { AXIsProcessTrusted() }

    private func attribute<T>(_ e: AXUIElement, _ name: String) -> T? {
        guard !Task.isCancelled else { return nil }
        bounded(e)
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v as? T : nil
    }
    /// A number that stays the same for as long as a window exists.
    private func number(_ w: AXUIElement) -> Int {
        if let k = windows.first(where: { CFEqual($0.0, w) }) { return k.1 }
        counted += 1
        if windows.count > 80 { windows.removeFirst(40) }
        windows.append((w, counted))
        return counted
    }
    private func focusedWindow(_ root: AXUIElement) -> AXUIElement? {
        attribute(root, kAXFocusedWindowAttribute) ?? attribute(root, kAXMainWindowAttribute) ?? (attribute(root, kAXWindowsAttribute) as [AXUIElement]?)?.first
    }
    /// The window that would receive input now, or 0 if there is none.
    func window(pid: pid_t) -> Int {
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.4)
        return focusedWindow(root).map(number) ?? 0
    }
    private static let names = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXPositionAttribute,
                                kAXSizeAttribute, kAXEnabledAttribute, kAXFocusedAttribute, kAXChildrenAttribute, kAXSelectedAttribute, "AXPlaceholderValue", kAXHelpAttribute, "AXVisibleChildren", kAXTitleUIElementAttribute, kAXIdentifierAttribute] as [String]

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
        try Task.checkCancellation()
        let clock = Stopwatch()
        let root = AXUIElementCreateApplication(pid)
        bounded(root)
        if prepared.insert(pid).inserted {
            // Chromium and Electron build their tree only when asked.
            AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
        guard let window = focusedWindow(root) else {
            throw SkyError(L("\(app) hat gerade kein offenes Fenster.", "\(app) has no open window."))
        }
        refs = [:]
        var nodes: [UINode] = [], url = "", next = 1
        let title: String = attribute(window, kAXTitleAttribute) ?? ""
        var bounds = CGRect.zero
        if let p: AnyObject = attribute(window, kAXPositionAttribute), let s: AnyObject = attribute(window, kAXSizeAttribute) { bounds = Self.rect(p, s) }
        let deadline = ContinuousClock.now + .milliseconds(850)
        var incomplete = false
        var stack: [(AXUIElement, Bool, CGRect, Int)] = [(window, false, bounds, 0)], visited = 0
        while visited < 3500, nodes.count < 700, ContinuousClock.now < deadline, let (e, page, clip, depth) = stack.popLast() {
            try Task.checkCancellation()
            visited += 1
            bounded(e)
            var raw: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(e, Self.names as CFArray, AXCopyMultipleAttributeOptions(), &raw) == .success, let v = raw as? [AnyObject], v.count == Self.names.count else { incomplete = true; continue }
            func str(_ i: Int) -> String { ((v[i] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
            let r = str(0), sub = str(1), frame = Self.rect(v[5], v[6])
            var area = clip
            if frame.width > 0, frame.height > 0 {
                if ["AXScrollArea", "AXWebArea", "AXWindow", "AXSheet"].contains(r) { area = r == "AXWebArea" ? clip : clip.intersection(frame); if area.isNull { continue } }
            }
            // An open menu may reach beyond its window.
            if r == "AXMenu" { area = .zero }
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
                if label.isEmpty, ["button", "link", "row", "menuitem", "tab", "radio", "heading"].contains(role) { label = innerText(e, 0, deadline) }
                var acts: Set<String> = []
                if !["text", "heading"].contains(role), role != "image" || inPage {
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
                                        value: secure ? "" : isField ? text : role == "slider" ? number.map { Self.amount($0) + self.range(e) } ?? "" : role == "menu" ? text : "", frame: frame, actions: acts,
                                        enabled: (v[7] as? Bool) ?? true, focused: (v[8] as? Bool) ?? false, secure: secure,
                                        selected: toggles ? (number ?? 0) > 0 : (v[10] as? Bool) ?? false, page: inPage))
                    nodes[nodes.count - 1].identifier = str(15)
                    refs[next] = Element(ax: e)
                    next += 1
                    leaf = ["button", "link", "text", "menu", "tab", "checkbox", "radio", "switch"].contains(role) && !(role == "link" && label.isEmpty)
                }
            }
            if leaf && !["AXPopUpButton", "AXMenuButton"].contains(r) || depth > 60 { continue }
            let kids = (v[13] as? [AXUIElement]).flatMap { $0.isEmpty ? nil : $0 } ?? (v[9] as? [AXUIElement]) ?? []
            if kids.count > 400 { incomplete = true }
            for k in kids.prefix(400).reversed() { stack.append((k, inPage, area, depth + 1)) }
        }
        try Task.checkCancellation()
        var result = UISnapshot(app: app, window: title, url: url, nodes: nodes, place: number(window))
        result.partial = incomplete || !stack.isEmpty
        if result.partial || clock.ms >= 200 {
            Trace.event("ax_scan", ["ms": .int(clock.ms), "visited": .int(visited), "partial": .bool(result.partial)])
        }
        return result
    }
    private func innerText(_ e: AXUIElement, _ depth: Int, _ deadline: ContinuousClock.Instant) -> String {
        guard depth < 5, ContinuousClock.now < deadline, let kids: [AXUIElement] = attribute(e, kAXChildrenAttribute) else { return "" }
        var parts: [String] = []
        for k in kids.prefix(8) {
            guard ContinuousClock.now < deadline, !Task.isCancelled else { break }
            // Never use editable/secure field contents as a parent label.
            let role: String = attribute(k, kAXRoleAttribute) ?? ""
            if ["AXTextField", "AXTextArea", "AXComboBox"].contains(role) { continue }
            let t: String = attribute(k, kAXValueAttribute) ?? attribute(k, kAXTitleAttribute) ?? attribute(k, kAXDescriptionAttribute) ?? ""
            let s = t.isEmpty ? innerText(k, depth + 1, deadline) : t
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

    static func amount(_ d: Double) -> String { d == d.rounded() && abs(d) < 1e9 ? String(Int(d)) : String(format: "%.2f", d) }
    private func range(_ e: AXUIElement) -> String {
        guard let a: NSNumber = attribute(e, kAXMinValueAttribute), let b: NSNumber = attribute(e, kAXMaxValueAttribute) else { return "" }
        return " (\(Self.amount(a.doubleValue)) to \(Self.amount(b.doubleValue)))"
    }

    // MARK: Menu bar

    /// Every command in the menu bar, without opening a menu. The Apple menu stays out: restart and log out live there.
    public func menus(pid: pid_t) throws -> [MenuCommand] {
        guard Self.trusted else { throw SkyError(L("Erlaube OpenSky die Bedienungshilfen unter Datenschutz & Sicherheit, damit es Fenster sehen und bedienen kann.", "Allow OpenSky under Privacy & Security → Accessibility so it can see and operate windows."), .auth) }
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.6)
        commands = [:]
        guard let bar: AXUIElement = attribute(root, kAXMenuBarAttribute), let tops: [AXUIElement] = attribute(bar, kAXChildrenAttribute) else { return [] }
        var out: [MenuCommand] = []
        let deadline = Date().addingTimeInterval(1.6)
        func walk(_ e: AXUIElement, _ path: [String]) {
            guard out.count < 500, path.count < 4, Date() < deadline else { return }
            for menu in (attribute(e, kAXChildrenAttribute) as [AXUIElement]?) ?? [] {
                for item in ((attribute(menu, kAXChildrenAttribute) as [AXUIElement]?) ?? []).prefix(60) {
                    guard Date() < deadline, !Task.isCancelled, out.count < 500 else { return }
                    guard let t: String = attribute(item, kAXTitleAttribute), !t.isEmpty else { continue }
                    let p = path + [t], kids: [AXUIElement] = attribute(item, kAXChildrenAttribute) ?? []
                    if kids.isEmpty {
                        out.append(MenuCommand(path: p, enabled: attribute(item, kAXEnabledAttribute) ?? true, checked: !((attribute(item, "AXMenuItemMarkChar") as String?) ?? "").isEmpty))
                        commands[p] = Element(ax: item)
                    } else { walk(item, p) }
                }
            }
        }
        for t in tops.dropFirst() { if let n: String = attribute(t, kAXTitleAttribute) { walk(t, [n]) } }
        return out
    }
    func choose(_ path: [String]) -> Bool { commands[path].map { [.success, .cannotComplete].contains(AXUIElementPerformAction($0.ax, kAXPressAction as CFString)) } ?? false }

    // MARK: Acting

    func contextMenu(_ id: Int) -> Bool { refs[id].map { [.success, .cannotComplete].contains(AXUIElementPerformAction($0.ax, kAXShowMenuAction as CFString)) } ?? false }
    func open(_ id: Int) -> Bool { refs[id].map { [.success, .cannotComplete].contains(AXUIElementPerformAction($0.ax, "AXOpen" as CFString)) } ?? false }
    func slide(_ id: Int, _ v: Double) -> Bool {
        guard let e = refs[id]?.ax, v.isFinite, abs(v) < 1e15 else { return false }
        // Integer and decimal sliders both exist, the number type has to fit.
        let old: NSNumber? = attribute(e, kAXValueAttribute)
        let n: NSNumber = old.map { CFNumberIsFloatType($0) } == false ? NSNumber(value: Int(v.rounded())) : NSNumber(value: v)
        return AXUIElementSetAttributeValue(e, kAXValueAttribute as CFString, n) == .success
    }

    func press(_ id: Int) -> Bool {
        // An open menu or dialog keeps the app from answering in time. The press did arrive, a second one would close it again.
        refs[id].map { [.success, .cannotComplete].contains(AXUIElementPerformAction($0.ax, kAXPressAction as CFString)) } ?? false
    }
    func focus(_ id: Int) -> Bool { refs[id].map { AXUIElementSetAttributeValue($0.ax, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success } ?? false }
    /// True once typed text would really land in this field, never in whatever had the focus before.
    func takesInput(_ id: Int, pid: pid_t) -> Bool {
        guard let e = refs[id]?.ax, let f: AXUIElement = attribute(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute) else { return false }
        if CFEqual(e, f) { return true }
        // Web editors often focus an inner element.
        var up: AXUIElement? = f
        for _ in 0..<6 { up = up.flatMap { attribute($0, kAXParentAttribute) }; if let up, CFEqual(up, e) { return true } }
        return false
    }
    /// Is this app really on top at that point? Something else may cover the control.
    func reaches(_ p: CGPoint, pid: pid_t) -> Bool {
        var hit: AXUIElement?, owner: pid_t = 0
        let system = AXUIElementCreateSystemWide()
        bounded(system)
        guard !Task.isCancelled, AXUIElementCopyElementAtPosition(system, Float(p.x), Float(p.y), &hit) == .success,
              let hit, AXUIElementGetPid(hit, &owner) == .success else { return false }
        return owner == pid
    }
    func holds(_ id: Int, _ text: String) -> Bool {
        guard let e = refs[id]?.ax else { return false }
        return (attribute(e, kAXValueAttribute) as String?) == text
    }
    func setValue(_ id: Int, _ text: String) -> Bool {
        guard let e = refs[id]?.ax else { return false }
        var ok = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(e, kAXValueAttribute as CFString, &ok) == .success, ok.boolValue,
              AXUIElementSetAttributeValue(e, kAXValueAttribute as CFString, text as CFString) == .success else { return false }
        return (attribute(e, kAXValueAttribute) as String?) == text
    }
    func scrollIntoView(_ id: Int) { if let e = refs[id]?.ax { AXUIElementPerformAction(e, "AXScrollToVisible" as CFString) } }
}
