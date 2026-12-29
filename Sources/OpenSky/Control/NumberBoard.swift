// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import OpenSkyCore
import QuartzCore

/// Small numbers next to the controls of the front window. They disappear as soon as anything changes.
@MainActor final class NumberBoard {
    private var panels: [NSPanel] = [], nodes: [UINode] = [], timer: DispatchWorkItem?, watch: Any?, apps: NSObjectProtocol?
    static let time = 20.0
    var visible: Bool { !nodes.isEmpty }
    subscript(_ n: Int) -> UINode? { nodes.indices.contains(n - 1) ? nodes[n - 1] : nil }

    /// Frames use the accessibility coordinate system with its origin at the top left of the main screen.
    func show(_ list: [UINode]) {
        hide()
        guard let main = NSScreen.screens.first, !list.isEmpty else { return }
        nodes = list
        for screen in NSScreen.screens {
            let mine = list.enumerated().filter { screen.frame.contains(CGPoint(x: $1.center.x, y: main.frame.maxY - $1.center.y)) }
            guard !mine.isEmpty else { continue }
            let p = NSPanel(contentRect: screen.frame, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
            p.title = "OpenSky Numbers"; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.ignoresMouseEvents = true; p.isReleasedWhenClosed = false
            p.level = .popUpMenu; p.hidesOnDeactivate = false; p.animationBehavior = .none
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
            let v = NSView(), root = CALayer(); v.wantsLayer = true; v.layer = root; p.contentView = v
            for (i, n) in mine { root.addSublayer(Self.chip(i + 1, CGPoint(x: n.frame.minX - screen.frame.minX, y: main.frame.maxY - n.frame.minY - screen.frame.minY), screen)) }
            p.alphaValue = 0; p.setFrame(screen.frame, display: false); p.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { $0.duration = 0.14; p.animator().alphaValue = 1 }
            panels.append(p)
        }
        let w = DispatchWorkItem { [weak self] in self?.hide() }
        timer = w; DispatchQueue.main.asyncAfter(deadline: .now() + Self.time, execute: w)
        // A click or scroll by hand moves things away from their numbers.
        watch = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .scrollWheel]) { [weak self] _ in MainActor.assumeIsolated { self?.hide() } }
        apps = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.hide() } }
    }
    func hide() {
        timer?.cancel(); timer = nil; nodes = []
        if let watch { NSEvent.removeMonitor(watch) }; watch = nil
        if let apps { NSWorkspace.shared.notificationCenter.removeObserver(apps) }; apps = nil
        for p in panels { NSAnimationContext.runAnimationGroup({ $0.duration = 0.12; p.animator().alphaValue = 0 }) { MainActor.assumeIsolated { p.orderOut(nil) } } }
        panels = []
    }
    static func chip(_ n: Int, _ corner: CGPoint, _ screen: NSScreen) -> CALayer {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold), s = "\(n)"
        let w = max(18, ceil((s as NSString).size(withAttributes: [.font: font]).width) + 10), h: CGFloat = 18
        let b = CALayer(), t = CATextLayer()
        // On the corner of the control, but never outside the screen.
        let x = min(max(corner.x - 4, 2), screen.frame.width - w - 2), y = min(max(corner.y + 4 - h, 2), screen.frame.height - h - 2)
        b.frame = CGRect(x: x, y: y, width: w, height: h); b.cornerRadius = h / 2; b.backgroundColor = NSColor(white: 0.08, alpha: 0.92).cgColor
        b.borderColor = Palette.sun.cgColor; b.borderWidth = 1; b.shadowColor = .black; b.shadowOpacity = 0.3; b.shadowRadius = 3; b.shadowOffset = CGSize(width: 0, height: -1)
        t.string = s; t.font = font; t.fontSize = 11.5; t.foregroundColor = .white; t.alignmentMode = .center; t.contentsScale = screen.backingScaleFactor
        t.frame = CGRect(x: 0, y: (h - 14.5) / 2, width: w, height: 14.5); b.addSublayer(t); b.contentsScale = screen.backingScaleFactor
        return b
    }
}
