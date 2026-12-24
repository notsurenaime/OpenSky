// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import OpenSkyCore

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.first == "--icon", arguments.count > 1 {
    try AppIcon.write(iconset: URL(fileURLWithPath: arguments[1])); exit(0)
}
if arguments.first == "--moods", arguments.count > 1 {
    // A contact sheet of the logo in every state, on light and dark, for design review.
    let moods: [Mood] = [.idle, .muted, .attentive, .listening, .thinking, .speaking, .done, .confirm, .error], n = 150
    let c = CGContext(data: nil, width: n * moods.count, height: n * 2 + 60, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    for row in 0..<2 {
        c.setFillColor(CGColor(gray: row == 0 ? 0.97 : 0.11, alpha: 1)); c.fill(CGRect(x: 0, y: row * n, width: n * moods.count, height: n))
        for (i, m) in moods.enumerated() {
            let v = MarkView(frame: NSRect(x: 0, y: 0, width: 96, height: 96)); v.set(m, animated: false); v.layout(); v.hear(0.5)
            CATransaction.flush()
            c.saveGState(); c.translateBy(x: CGFloat(i * n + 27), y: CGFloat(row * n + 27)); v.layer!.render(in: c); c.restoreGState()
        }
    }
    for (k, size) in [16, 22, 32, 44].enumerated() { c.setFillColor(CGColor(gray: 0.97, alpha: 1)); if k == 0 { c.fill(CGRect(x: 0, y: n * 2, width: 600, height: 60)) }
        LogoShape.draw(c, CGRect(x: 20 + k * 70, y: n * 2 + 8, width: size, height: size), ring: .black, dot: .black) }
    try NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: arguments[1])); exit(0)
}

// Only one instance, so there is only one microphone and one shortcut.
let posing = arguments.first == "--pose"
if !posing, let id = Bundle.main.bundleIdentifier, let other = NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: { $0 != .current }) {
    other.activate(); exit(0)
}
MainActor.assumeIsolated {
    let app = NSApplication.shared, delegate = AppDelegate()
    if let i = arguments.firstIndex(of: "--simulate"), i + 1 < arguments.count { delegate.simulation = arguments[i + 1] }
    if posing { Pose.start(delegate, arguments) } else { app.delegate = delegate }
    withExtendedLifetime(delegate) { app.run() }
}
