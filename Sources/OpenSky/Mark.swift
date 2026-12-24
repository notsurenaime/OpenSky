// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import Metal
import QuartzCore
import SwiftUI

/// What the logo expresses. Bars appear only while somebody talks or a task runs, never at rest.
enum Mood: Equatable {
    case idle, muted, attentive, listening, thinking, speaking, done, confirm, error
}

/// The outline of the lens as a flat shape, for the menu bar and for machines without Metal.
enum LogoShape {
    static func path(_ r: CGRect) -> CGPath {
        let p = CGMutablePath(), s = min(r.width, r.height) / 2 / 0.9
        for i in 0...180 {
            let u = Double(i) / 180 * 2 * .pi, k = s * (0.847 + 0.05 * sin(8 * u) + 0.012 * cos(5 * u))
            let q = CGPoint(x: r.midX + k * cos(u), y: r.midY + k * sin(u))
            if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
        }
        p.closeSubpath()
        return p
    }
    /// Filled with the ring cut out when ready, only an outline when muted.
    static func draw(_ c: CGContext, _ r: CGRect, muted: Bool, color: CGColor) {
        let s = min(r.width, r.height)
        c.saveGState(); c.setFillColor(color); c.setStrokeColor(color)
        if muted { c.setLineWidth(s * 0.085); c.setLineJoin(.round); c.addPath(path(r.insetBy(dx: s * 0.045, dy: s * 0.045))); c.strokePath() }
        else {
            let a = CGFloat.pi / 4, m = CGPoint(x: r.midX, y: r.midY), k = s * 0.19, ring = CGMutablePath()
            ring.addArc(center: m, radius: k, startAngle: a + 0.8, endAngle: a - 0.8, clockwise: false)
            let d = s * 0.06, dot = CGPoint(x: m.x + k * 1.1 * cos(a), y: m.y + k * 1.1 * sin(a))
            let hole = CGMutablePath(); hole.addPath(ring.copy(strokingWithWidth: s * 0.09, lineCap: .round, lineJoin: .round, miterLimit: 1))
            hole.addEllipse(in: CGRect(x: dot.x - d, y: dot.y - d, width: 2 * d, height: 2 * d))
            c.addPath(path(r).subtracting(hole)); c.fillPath()
        }
        c.restoreGState()
    }
    static func menuImage(muted: Bool) -> NSImage {
        let i = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { r in
            guard let c = NSGraphicsContext.current?.cgContext else { return false }
            draw(c, r.insetBy(dx: 0.5, dy: 0.5), muted: muted, color: NSColor.black.cgColor)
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

/// The living logo: a glass lens. It draws frames only while something moves. At rest the last frame stands and the app sleeps.
final class MarkView: NSView {
    /// Draws plain pictures instead of live frames, for pictures made without the window server.
    nonisolated(unsafe) static var still = false
    private let glass = CAMetalLayer()
    private var link: CADisplayLink?, before = 0.0
    private(set) var mood: Mood = .idle
    private var look = LensLook(), speed = Float(0), pace = Float(0), level = Float(0), pointer: SIMD2<Float>?
    private var smooth: MTLTexture?, depth: MTLTexture?
    private var calm: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        glass.device = Lens.shared?.device; glass.pixelFormat = .bgra8Unorm; glass.isOpaque = false; glass.maximumDrawableCount = 3
        glass.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        glass.shadowColor = CGColor(srgbRed: 0, green: 0.08, blue: 0.25, alpha: 1); glass.shadowOpacity = 0.24; glass.shadowRadius = 3; glass.shadowOffset = CGSize(width: 0, height: -1.5)
        layer?.addSublayer(glass)
        look.time = 2; settle()
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }

    override func layout() { super.layout(); fit() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); fit() }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate(); link = nil
        guard window != nil, !Self.still else { return }
        link = displayLink(target: self, selector: #selector(tick)); link?.isPaused = true
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link?.add(to: .main, forMode: .common)
        fit(); wake()
    }
    private func fit() {
        let s = min(bounds.width, bounds.height), k = window?.backingScaleFactor ?? 2, px = CGSize(width: (s * k).rounded(), height: (s * k).rounded())
        guard s > 0, glass.drawableSize != px || glass.bounds.width != s else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        glass.bounds = CGRect(x: 0, y: 0, width: s, height: s); glass.position = CGPoint(x: bounds.midX, y: bounds.midY)
        glass.contentsScale = k; glass.drawableSize = px
        CATransaction.commit()
        smooth = nil; depth = nil
        draw()
    }

    func set(_ m: Mood, animated: Bool = true) {
        guard m != mood else { return }
        look.previous = look.sign; mood = m; look.sign = sign; look.elapsed = 0; level = 0
        if animated && !calm { wake() } else { settle(); draw() }
    }
    /// Voice level from 0 to 1 while listening or speaking.
    func hear(_ v: Double) {
        guard mood == .listening || mood == .speaking else { return }
        level = Float(min(1, max(0, v)))
        if Self.still || calm { look.energy = level; spread(); draw() }
    }

    private var sign: Float {
        switch mood { case .idle: 0; case .listening, .speaking: 1; case .thinking: 2; case .done: 3; case .error: 4; case .confirm: 5; case .attentive: 6; case .muted: 7 }
    }
    private var tint: LensTint { switch mood { case .confirm: .amber; case .error: .coral; case .muted: .mist; default: .sky } }
    private var radius: Float { (mood == .idle || mood == .muted ? 0.96 : mood == .listening || mood == .speaking ? 0.98 : 0.92) }
    /// Only these states keep moving. All others come to rest.
    private var busy: Bool { [.listening, .speaking, .thinking].contains(mood) }
    private var turning: Float { mood == .thinking ? 1.5 : mood == .speaking ? 0.7 : 0.35 }

    private func settle() { look.radius = radius; look.tint = tint; look.elapsed = 1; look.sign = sign; look.previous = look.sign; look.energy = 0; speed = 0; pace = 0; look.tilt = .zero; look.hover = 0; spread() }
    private func spread() { let e = look.energy; look.bands = SIMD4(0.82, 0.74, 0.55, 0.48) * e }
    private func wake() { guard let link, link.isPaused, !Self.still else { return }; before = 0; link.isPaused = false }

    @objc private func tick(_ l: CADisplayLink) {
        let dt = Float(before == 0 ? 1.0 / 60 : min(0.05, l.targetTimestamp - before)); before = l.targetTimestamp
        func near(_ a: Float, _ b: Float, _ rate: Float) -> Float { a + (b - a) * (1 - exp(-rate * dt)) }
        pace = near(pace, busy ? 1 : 0, busy ? 6 : 2.6)
        look.time += dt * pace; look.spin += dt * pace * turning; look.elapsed = min(10, look.elapsed + dt)
        look.energy = near(look.energy, level, level > look.energy ? 26 : 11); spread()
        let goal = radius + (pointer == nil ? 0 : 0.05)
        for _ in 0..<2 { let h = dt / 2; speed += (230 * (goal - look.radius) - 17 * speed) * h; look.radius += speed * h }
        look.tint = look.tint.toward(tint, 1 - exp(-12 * dt))
        look.tilt += ((pointer ?? .zero) - look.tilt) * (1 - exp(-10 * dt))
        draw()
        let lean = look.tilt - (pointer ?? .zero)
        if !busy, pace < 0.004, look.elapsed > 1, abs(goal - look.radius) < 0.0008, abs(speed) < 0.004, look.energy < 0.004, abs(lean.x) + abs(lean.y) < 0.004 {
            look.tint = tint; look.energy = 0; l.isPaused = true
        }
    }

    private func draw() {
        guard glass.drawableSize.width > 0 else { return }
        let px = Int(glass.drawableSize.width)
        guard let lens = Lens.shared else {
            guard let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            LogoShape.draw(c, CGRect(x: 0, y: 0, width: px, height: px).insetBy(dx: CGFloat(px) * 0.08, dy: CGFloat(px) * 0.08), muted: mood == .muted, color: Palette.low.cgColor)
            glass.contents = c.makeImage(); return
        }
        if Self.still { CATransaction.begin(); CATransaction.setDisableActions(true); layer?.contents = lens.image(look, px); glass.isHidden = true; CATransaction.commit(); return }
        guard window != nil, let d = glass.nextDrawable(), let b = lens.queue.makeCommandBuffer() else { return }
        if smooth == nil { smooth = lens.scratch(.bgra8Unorm, px); depth = lens.scratch(.depth32Float, px) }
        lens.draw(look, into: lens.pass(d.texture, smooth, depth), b)
        b.present(d); b.commit()
    }

    // The lens leans towards the pointer.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways], owner: self))
    }
    override func mouseEntered(with e: NSEvent) { mouseMoved(with: e) }
    override func mouseMoved(with e: NSEvent) {
        guard !calm, bounds.width > 0 else { return }
        let p = convert(e.locationInWindow, from: nil)
        pointer = SIMD2(Float((p.x / bounds.width - 0.5) * 0.9), Float((p.y / bounds.height - 0.5) * 0.9)); wake()
    }
    override func mouseExited(with e: NSEvent) { pointer = nil; wake() }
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
    /// Drawn once. Views may be rebuilt many times a second.
    @MainActor static let image = NSImage(data: draw(256)) ?? NSImage()
    /// Draws the app icon: the lens on a night sky.
    static func draw(_ px: Int) -> Data {
        let s = CGFloat(px), space = CGColorSpace(name: CGColorSpace.sRGB)!
        let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.interpolationQuality = .high
        func rgb(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
        let r = CGRect(x: s * 0.098, y: s * 0.098, width: s * 0.804, height: s * 0.804)
        let tile = CGPath(roundedRect: r, cornerWidth: s * 0.185, cornerHeight: s * 0.185, transform: nil)
        c.saveGState(); c.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03, color: CGColor(gray: 0, alpha: 0.32)); c.addPath(tile); c.setFillColor(CGColor(gray: 0, alpha: 1)); c.fillPath(); c.restoreGState()
        c.saveGState(); c.addPath(tile); c.clip()
        let bg = CGGradient(colorsSpace: space, colors: [rgb(0.025, 0.04, 0.10), rgb(0.16, 0.22, 0.37)] as CFArray, locations: [0, 1])!
        c.drawLinearGradient(bg, start: CGPoint(x: r.midX, y: r.minY), end: CGPoint(x: r.midX, y: r.maxY), options: [])
        let glow = CGGradient(colorsSpace: space, colors: [rgb(0.20, 0.55, 1, 0.42), rgb(0.20, 0.55, 1, 0)] as CFArray, locations: [0, 1])!
        c.drawRadialGradient(glow, startCenter: CGPoint(x: r.midX, y: r.midY), startRadius: 0, endCenter: CGPoint(x: r.midX, y: r.midY), endRadius: s * 0.44, options: [])
        let m = r.insetBy(dx: r.width * 0.04, dy: r.width * 0.04)
        var look = LensLook(); look.time = 2; look.radius = 1
        c.setShadow(offset: CGSize(width: 0, height: -s * 0.018), blur: s * 0.045, color: rgb(0, 0.02, 0.08, 0.55))
        if let i = Lens.shared?.image(look, min(2048, max(128, Int(m.width.rounded()) * 2))) { c.draw(i, in: m) }
        else { LogoShape.draw(c, m.insetBy(dx: m.width * 0.08, dy: m.width * 0.08), muted: false, color: Palette.high.cgColor) }
        c.setShadow(offset: .zero, blur: 0, color: nil)
        c.addPath(tile); c.setStrokeColor(rgb(1, 1, 1, 0.14)); c.setLineWidth(s * 0.006); c.strokePath()
        c.restoreGState()
        return NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
    }
    static func write(iconset dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for n in [16, 32, 128, 256, 512] { try draw(n).write(to: dir.appendingPathComponent("icon_\(n)x\(n).png")); try draw(n * 2).write(to: dir.appendingPathComponent("icon_\(n)x\(n)@2x.png")) }
    }
}
