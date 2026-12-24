// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import QuartzCore
import SwiftUI

/// What the logo expresses. There is no waveform. The ring is the horizon and the dot is the sun.
enum Mood: Equatable {
    case idle, muted, attentive, listening, thinking, speaking, done, confirm, error
}

/// One geometry for the logo everywhere: orb, menu bar, app icon.
enum LogoShape {
    static let radius = 0.335, line = 0.112, gap = 74.0, dot = 0.088, dotRadius = 0.375, angle = 45.0
    static func ring(_ s: CGFloat) -> CGPath {
        let p = CGMutablePath(), a = CGFloat(angle) * .pi / 180
        p.addArc(center: CGPoint(x: s / 2, y: s / 2), radius: s * radius, startAngle: a, endAngle: a + 2 * .pi, clockwise: false)
        return p
    }
    static func dotCenter(_ s: CGFloat) -> CGPoint {
        let a = CGFloat(angle) * .pi / 180
        return CGPoint(x: s / 2 + s * dotRadius * cos(a), y: s / 2 + s * dotRadius * sin(a))
    }
    /// Flat drawing for the menu bar and the icon.
    static func draw(_ c: CGContext, _ r: CGRect, ring color: CGColor, dot sun: CGColor?, fillRing: ((CGContext) -> Void)? = nil) {
        let s = min(r.width, r.height)
        c.saveGState(); c.translateBy(x: r.midX - s / 2, y: r.midY - s / 2)
        let a = CGFloat(angle) * .pi / 180, g = CGFloat(gap) * .pi / 360
        c.setLineWidth(s * line); c.setLineCap(.round)
        c.addArc(center: CGPoint(x: s / 2, y: s / 2), radius: s * radius, startAngle: a + g, endAngle: a - g, clockwise: false)
        if let fillRing { c.replacePathWithStrokedPath(); c.saveGState(); c.clip(); fillRing(c); c.restoreGState() }
        else { c.setStrokeColor(color); c.strokePath() }
        if let sun { let q = dotCenter(s), d = s * dot; c.setFillColor(sun); c.fillEllipse(in: CGRect(x: q.x - d, y: q.y - d, width: 2 * d, height: 2 * d)) }
        c.restoreGState()
    }
    static func menuImage(muted: Bool) -> NSImage {
        let i = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { r in
            guard let c = NSGraphicsContext.current?.cgContext else { return false }
            draw(c, r.insetBy(dx: 0.5, dy: 0.5), ring: NSColor.black.cgColor, dot: muted ? nil : NSColor.black.cgColor)
            return true
        }
        i.isTemplate = true
        return i
    }
}

enum Palette {
    static let high = NSColor(srgbRed: 0.42, green: 0.80, blue: 1.00, alpha: 1)
    static let low = NSColor(srgbRed: 0.16, green: 0.42, blue: 1.00, alpha: 1)
    static let sun = NSColor(srgbRed: 1.00, green: 0.66, blue: 0.22, alpha: 1)
    static let amber = NSColor(srgbRed: 1.00, green: 0.62, blue: 0.10, alpha: 1)
    static let red = NSColor(srgbRed: 1.00, green: 0.36, blue: 0.33, alpha: 1)
}

/// The living logo. All motion is Core Animation, so the app process sleeps while it moves.
final class MarkView: NSView {
    private let sky = CAGradientLayer(), ring = CAShapeLayer(), turn = CALayer(), orbit = CALayer(), dot = CALayer(), check = CAShapeLayer()
    private let ripples = [CAShapeLayer(), CAShapeLayer()]
    private(set) var mood: Mood = .idle
    private var level = 0.0
    private var calm: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        sky.colors = [Palette.high.cgColor, Palette.low.cgColor]
        sky.startPoint = CGPoint(x: 0.75, y: 1); sky.endPoint = CGPoint(x: 0.25, y: 0)
        ring.fillColor = nil; ring.strokeColor = NSColor.black.cgColor; ring.lineCap = .round
        turn.addSublayer(ring); sky.mask = turn
        check.fillColor = nil; check.lineCap = .round; check.lineJoin = .round; check.strokeColor = NSColor(srgbRed: 0.28, green: 0.60, blue: 1, alpha: 1).cgColor; check.strokeEnd = 0
        for r in ripples { r.fillColor = nil; r.strokeColor = Palette.sun.cgColor; r.opacity = 0; layer?.addSublayer(r) }
        layer?.addSublayer(sky); layer?.addSublayer(orbit); orbit.addSublayer(dot); layer?.addSublayer(check)
        dot.backgroundColor = Palette.sun.cgColor
        dot.shadowColor = Palette.sun.cgColor; dot.shadowOffset = .zero; dot.shadowOpacity = 0
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }

    private var laid = CGSize.zero
    override func layout() {
        super.layout()
        guard bounds.size != laid else { return }
        laid = bounds.size
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let s = min(bounds.width, bounds.height), box = CGRect(x: 0, y: 0, width: s, height: s)
        for l in [sky, turn, ring, orbit, check] as [CALayer] { l.bounds = box; l.position = CGPoint(x: s / 2, y: s / 2) }
        ring.path = LogoShape.ring(s)
        let d = s * LogoShape.dot * 2
        dot.bounds = CGRect(x: 0, y: 0, width: d, height: d); dot.cornerRadius = d / 2
        dot.shadowRadius = s * 0.09; dot.shadowPath = CGPath(ellipseIn: dot.bounds, transform: nil)
        let c = CGMutablePath()
        c.move(to: CGPoint(x: s * 0.355, y: s * 0.495)); c.addLine(to: CGPoint(x: s * 0.46, y: s * 0.39)); c.addLine(to: CGPoint(x: s * 0.655, y: s * 0.605))
        check.path = c; check.lineWidth = s * 0.092
        for r in ripples { r.bounds = box; r.position = CGPoint(x: s / 2, y: s / 2); r.lineWidth = s * 0.03
            r.path = CGPath(ellipseIn: box.insetBy(dx: s * 0.17, dy: s * 0.17), transform: nil) }
        CATransaction.commit()
        apply(animated: false)
    }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); let k = window?.backingScaleFactor ?? 2
        for l in [sky, ring, turn, orbit, dot, check] as [CALayer] + ripples { l.contentsScale = k } }

    func set(_ m: Mood, animated: Bool = true) { guard m != mood else { return }; mood = m; level = 0; apply(animated: animated) }

    /// Voice level from 0 to 1 while listening or speaking.
    func hear(_ v: Double) {
        guard mood == .listening || mood == .speaking, abs(v - level) > 0.015 else { return }
        level = v
        CATransaction.begin(); CATransaction.setAnimationDuration(0.09); CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        dot.transform = CATransform3DMakeScale(size, size, 1)
        CATransaction.commit()
    }
    private var size: CGFloat {
        switch mood { case .listening: 1.75 + 1.5 * level; case .speaking: 1.9 + 0.7 * level; case .confirm: 1.7; case .done: 0.01; case .error: 1.15; default: 1 }
    }

    private func apply(animated: Bool) {
        let s = min(bounds.width, bounds.height)
        guard s > 0 else { return }
        CATransaction.begin()
        if !animated || calm { CATransaction.setDisableActions(true) }
        CATransaction.setAnimationDuration(0.36); CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1))
        let closed = [.attentive, .listening, .speaking, .confirm, .done].contains(mood), centred = [.listening, .speaking, .confirm, .done].contains(mood)
        let gap = CGFloat(mood == .thinking ? 128 : LogoShape.gap) / 720
        ring.strokeStart = closed ? 0 : gap; ring.strokeEnd = closed ? 1 : 1 - gap
        ring.lineWidth = s * (closed ? (mood == .attentive ? 0.085 : 0.062) : LogoShape.line)
        dot.position = centred ? CGPoint(x: s / 2, y: s / 2) : LogoShape.dotCenter(s)
        dot.transform = CATransform3DMakeScale(size, size, 1)
        dot.opacity = mood == .muted || mood == .done ? 0 : 1
        dot.shadowOpacity = centred ? 0.55 : 0
        let warm = mood == .confirm ? Palette.amber : mood == .error ? Palette.red : Palette.sun
        dot.backgroundColor = warm.cgColor; dot.shadowColor = warm.cgColor
        sky.colors = mood == .confirm ? [Palette.sun.cgColor, Palette.amber.cgColor] : [Palette.high.cgColor, Palette.low.cgColor]
        sky.opacity = mood == .muted ? 0.55 : 1
        check.opacity = mood == .done ? 1 : 0
        CATransaction.commit()

        // Repeating motion only where something really happens.
        spin(mood == .thinking && !calm)
        ripple(mood == .speaking && !calm)
        dot.removeAnimation(forKey: "breathe"); dot.removeAnimation(forKey: "nudge")
        if mood == .confirm, !calm {
            let a = CABasicAnimation(keyPath: "opacity"); a.fromValue = 1; a.toValue = 0.45; a.duration = 0.9; a.autoreverses = true; a.repeatCount = .infinity
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut); dot.add(a, forKey: "breathe")
        }
        if mood == .error, animated, !calm {
            let a = CAKeyframeAnimation(keyPath: "transform.translation.x"); a.values = [0, -s * 0.05, s * 0.04, -s * 0.02, 0]; a.duration = 0.32; a.isAdditive = true
            dot.add(a, forKey: "nudge")
        }
        CATransaction.begin(); CATransaction.setDisableActions(true); check.strokeEnd = mood == .done ? 1 : 0; CATransaction.commit()
        if mood == .done, animated, !calm {
            let a = CABasicAnimation(keyPath: "strokeEnd"); a.fromValue = 0; a.toValue = 1; a.duration = 0.3; a.beginTime = CACurrentMediaTime() + 0.08; a.fillMode = .backwards
            a.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0, 0.1, 1); check.add(a, forKey: "draw")
        }
    }
    private func spin(_ on: Bool) {
        for l in [turn, orbit] {
            if on, l.animation(forKey: "spin") == nil {
                let a = CABasicAnimation(keyPath: "transform.rotation.z"); a.byValue = -2 * Double.pi; a.duration = 1.15; a.repeatCount = .infinity
                l.add(a, forKey: "spin")
            } else if !on, l.animation(forKey: "spin") != nil {
                // Finish the turn forwards instead of snapping back.
                let now = (l.presentation()?.value(forKeyPath: "transform.rotation.z") as? Double) ?? 0
                l.removeAnimation(forKey: "spin")
                var rest = now.truncatingRemainder(dividingBy: 2 * .pi); if rest < 0 { rest += 2 * .pi }
                let a = CABasicAnimation(keyPath: "transform.rotation.z"); a.fromValue = rest; a.toValue = 0; a.duration = 0.18 + 0.3 * rest / (2 * .pi)
                a.timingFunction = CAMediaTimingFunction(name: .easeOut); l.add(a, forKey: "settle")
            }
        }
    }
    private func ripple(_ on: Bool) {
        for (i, r) in ripples.enumerated() {
            r.removeAnimation(forKey: "ripple")
            guard on else { continue }
            let z = CABasicAnimation(keyPath: "transform.scale"); z.fromValue = 0.35; z.toValue = 0.98
            let o = CAKeyframeAnimation(keyPath: "opacity"); o.values = [0, 0.6, 0]; o.keyTimes = [0, 0.25, 1]
            let g = CAAnimationGroup(); g.animations = [z, o]; g.duration = 1.5; g.repeatCount = .infinity; g.timeOffset = Double(i) * 0.75
            g.timingFunction = CAMediaTimingFunction(name: .easeOut); r.add(g, forKey: "ripple")
        }
    }
}

struct Mark: NSViewRepresentable {
    var mood: Mood
    var level: LevelBox?
    func makeNSView(context: Context) -> MarkView { let v = MarkView(); v.set(mood, animated: false); level?.view = v; return v }
    func updateNSView(_ v: MarkView, context: Context) { v.set(mood); level?.view = v }
}
/// Passes voice levels straight to the layer, without redrawing SwiftUI.
@MainActor final class LevelBox { weak var view: MarkView?; func hear(_ v: Double) { view?.hear(v) } }

enum AppIcon {
    /// Draws the app icon: the ring over a dawn sky.
    static func draw(_ px: Int) -> Data {
        let s = CGFloat(px), space = CGColorSpace(name: CGColorSpace.sRGB)!
        let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let r = CGRect(x: s * 0.098, y: s * 0.098, width: s * 0.804, height: s * 0.804)
        let tile = CGPath(roundedRect: r, cornerWidth: s * 0.185, cornerHeight: s * 0.185, transform: nil)
        c.saveGState(); c.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03, color: CGColor(gray: 0, alpha: 0.32)); c.addPath(tile); c.setFillColor(CGColor(gray: 0, alpha: 1)); c.fillPath(); c.restoreGState()
        c.saveGState(); c.addPath(tile); c.clip()
        func rgb(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
        let bg = CGGradient(colorsSpace: space, colors: [rgb(0.03, 0.07, 0.24), rgb(0.07, 0.24, 0.66), rgb(0.28, 0.60, 0.98)] as CFArray, locations: [0, 0.55, 1])!
        c.drawLinearGradient(bg, start: CGPoint(x: r.midX - s * 0.1, y: r.minY), end: CGPoint(x: r.midX + s * 0.1, y: r.maxY), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        let m = r.insetBy(dx: r.width * 0.13, dy: r.width * 0.13), q = LogoShape.dotCenter(m.width), sun = CGPoint(x: m.minX + q.x, y: m.minY + q.y)
        let glow = CGGradient(colorsSpace: space, colors: [rgb(1, 0.80, 0.50, 0.75), rgb(1, 0.72, 0.42, 0.22), rgb(1, 0.7, 0.4, 0)] as CFArray, locations: [0, 0.4, 1])!
        c.drawRadialGradient(glow, startCenter: sun, startRadius: 0, endCenter: sun, endRadius: s * 0.27, options: [])
        LogoShape.draw(c, m, ring: rgb(1, 1, 1), dot: rgb(1, 0.80, 0.42)) { c in
            let g = CGGradient(colorsSpace: space, colors: [rgb(0.74, 0.86, 1), rgb(1, 1, 1)] as CFArray, locations: [0, 1])!
            c.drawLinearGradient(g, start: CGPoint(x: m.width * 0.2, y: 0), end: CGPoint(x: m.width * 0.8, y: m.width), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        c.addPath(tile); c.setStrokeColor(rgb(1, 1, 1, 0.16)); c.setLineWidth(s * 0.006); c.strokePath()
        c.restoreGState()
        return NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
    }
    static func write(iconset dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for n in [16, 32, 128, 256, 512] { try draw(n).write(to: dir.appendingPathComponent("icon_\(n)x\(n).png")); try draw(n * 2).write(to: dir.appendingPathComponent("icon_\(n)x\(n)@2x.png")) }
    }
}
