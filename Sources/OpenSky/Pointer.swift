// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import QuartzCore

/// OpenSky's own pointer. It shows where something is or where a click is about to land. The real mouse never moves.
@MainActor final class Pointer {
    private let panel: NSPanel, root = CALayer(), sun = CALayer(), halo = CAShapeLayer(), chip = CATextLayer(), chipBack = CALayer()
    private var at: CGPoint?, hide: DispatchWorkItem?

    init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
        panel.title = "OpenSky Pointer"; panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false; panel.ignoresMouseEvents = true
        panel.level = .popUpMenu; panel.hidesOnDeactivate = false; panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        let v = NSView(); v.wantsLayer = true; v.layer = root; panel.contentView = v
        halo.fillColor = Palette.sun.withAlphaComponent(0.14).cgColor; halo.strokeColor = Palette.sun.cgColor; halo.lineWidth = 2
        halo.path = CGPath(ellipseIn: CGRect(x: -22, y: -22, width: 44, height: 44), transform: nil); halo.opacity = 0
        sun.bounds = CGRect(x: 0, y: 0, width: 16, height: 16); sun.cornerRadius = 8; sun.backgroundColor = Palette.sun.cgColor
        sun.borderColor = .white; sun.borderWidth = 2; sun.shadowColor = .black; sun.shadowOpacity = 0.35; sun.shadowRadius = 5; sun.shadowOffset = CGSize(width: 0, height: -1)
        chipBack.backgroundColor = NSColor(white: 0.08, alpha: 0.88).cgColor; chipBack.cornerRadius = 11; chipBack.opacity = 0
        chip.fontSize = 12; chip.font = NSFont.systemFont(ofSize: 12, weight: .medium); chip.foregroundColor = .white; chip.truncationMode = .end; chip.alignmentMode = .center
        chipBack.addSublayer(chip); for l in [halo, sun, chipBack] as [CALayer] { root.addSublayer(l) }
    }
    /// `target` uses the accessibility coordinate system with its origin at the top left of the main screen.
    func fly(to target: CGPoint, label: String, click: Bool) async {
        guard let main = NSScreen.screens.first else { return }
        let p = CGPoint(x: target.x, y: main.frame.maxY - target.y)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(p) }) else { return }
        hide?.cancel()
        if panel.frame != screen.frame { panel.setFrame(screen.frame, display: false); at = nil }
        let k = screen.backingScaleFactor; for l in [sun, chip, chipBack, halo] as [CALayer] { l.contentsScale = k }
        let o = screen.frame.origin, end = CGPoint(x: p.x - o.x, y: p.y - o.y), mouse = NSEvent.mouseLocation
        let start = at ?? CGPoint(x: mouse.x - o.x, y: mouse.y - o.y), d = hypot(end.x - start.x, end.y - start.y)
        let calm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, time = calm ? 0.01 : click ? min(0.09, 0.035 + d / 16000) : min(0.34, 0.13 + d / 5200)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        sun.position = end; sun.opacity = 1; halo.position = end; halo.opacity = click ? 0 : 1
        let w = min(260, (label as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium)]).width + 22)
        let below = end.y < 80, right = min(max(end.x, w / 2 + 8), screen.frame.width - w / 2 - 8)
        chipBack.bounds = CGRect(x: 0, y: 0, width: w, height: 22); chipBack.position = CGPoint(x: right, y: end.y + (below ? 38 : -38)); chip.frame = CGRect(x: 8, y: 3, width: w - 16, height: 16)
        chip.string = label; chipBack.opacity = click || label.isEmpty ? 0 : 1
        CATransaction.commit()
        if !panel.isVisible { panel.alphaValue = 1; panel.orderFrontRegardless() }
        let path = CGMutablePath(), lift = min(d * 0.09, 46), n = max(d, 1)
        path.move(to: start); path.addQuadCurve(to: end, control: CGPoint(x: (start.x + end.x) / 2 - (end.y - start.y) / n * lift, y: (start.y + end.y) / 2 + (end.x - start.x) / n * lift))
        let a = CAKeyframeAnimation(keyPath: "position"); a.path = path; a.duration = time; a.calculationMode = .paced; a.timingFunction = CAMediaTimingFunction(controlPoints: 0.45, 0, 0.15, 1)
        sun.add(a, forKey: "fly")
        at = end
        try? await Task.sleep(for: .seconds(time + 0.02))
        pulse(click, calm)
        let w1 = DispatchWorkItem { [weak self] in self?.dismiss() }
        hide = w1; DispatchQueue.main.asyncAfter(deadline: .now() + (click ? 1.1 : 6), execute: w1)
    }
    private func pulse(_ click: Bool, _ calm: Bool) {
        guard !calm else { return }
        let s = CABasicAnimation(keyPath: "transform.scale"); s.fromValue = click ? 0.3 : 1.7; s.toValue = click ? 1.35 : 1
        let o = CABasicAnimation(keyPath: "opacity"); o.fromValue = click ? 1 : 0; o.toValue = click ? 0 : 1
        let g = CAAnimationGroup(); g.animations = [s, o]; g.duration = click ? 0.38 : 0.3; g.timingFunction = CAMediaTimingFunction(name: .easeOut); halo.add(g, forKey: "pulse")
        if click { let b = CAKeyframeAnimation(keyPath: "transform.scale"); b.values = [1, 0.72, 1]; b.duration = 0.2; sun.add(b, forKey: "tap") }
    }
    func dismiss() {
        hide?.cancel(); at = nil
        guard panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.18; panel.animator().alphaValue = 0 }) { [weak self] in MainActor.assumeIsolated { if self?.at == nil { self?.panel.orderOut(nil) } } }
    }
}
