// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import OpenSkyCore
import SwiftUI

/// Draws every interface state into PNG files, for design review and the README. Nothing is captured from the screen.
/// `OpenSky --pose <folder> [light|dark]`
@MainActor enum Pose {
    static func start(_ d: AppDelegate, _ a: [String]) {
        NSApp.setActivationPolicy(.prohibited); MarkView.still = true
        let dir = URL(fileURLWithPath: a[1]), dark = a.contains("dark"), look = NSAppearance(named: dark ? .darkAqua : .aqua)!
        NSApp.appearance = look
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let s = d.session
        func picture<V: View>(_ v: V, _ size: NSSize, _ name: String, wait: Int = 700) async {
            let w = NSWindow(contentRect: NSRect(origin: NSPoint(x: -9000, y: -9000), size: size), styleMask: .borderless, backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false; w.appearance = look
            let h = NSHostingView(rootView: v.frame(width: size.width, height: size.height)); w.contentView = h; w.orderFrontRegardless()
            try? await Task.sleep(for: .milliseconds(wait))
            h.layoutSubtreeIfNeeded()
            let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            r.size = size; h.cacheDisplay(in: h.bounds, to: r)
            try? r.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent((dark ? "dark-" : "") + name + ".png")); w.orderOut(nil)
        }
        let sky = LinearGradient(colors: dark ? [Color(red: 0.05, green: 0.08, blue: 0.2), Color(red: 0.15, green: 0.2, blue: 0.38)] : [Color(red: 0.62, green: 0.8, blue: 0.98), Color(red: 0.93, green: 0.92, blue: 0.95)], startPoint: .top, endPoint: .bottom)
        func capsule(_ n: String) async { await picture(ZStack { sky; CapsuleView(session: s, flat: true) }, NSSize(width: 440, height: 170), n) }
        Task { @MainActor in
            if a.contains("workspace") {
                for index in 0..<4 {
                    await picture(WorkspaceView(engine:d.engine,signals:d.signals,front:FrontApp(name:"Finder"),page:index),NSSize(width:800,height:540),"workspace-\(index)",wait:320)
                }
                exit(0)
            }
            s.pose(.idle); await capsule("1-idle")
            s.pose(.listening, heard: L("Mach das Wohnzimmer gemütlich und spiel", "Make the living room cosy and play")); await capsule("2-listening")
            s.pose(.thinking, heard: L("Mach das Wohnzimmer gemütlich und spiel leise Jazz", "Make the living room cosy and play soft jazz")); await capsule("3-thinking")
            s.pose(.done, text: L("Wohnzimmer auf 35 %, warm", "Living room at 35 %, warm"), open: true); await capsule("4-done")
            s.pose(.answer, text: L("Morgen wird es in Hamburg **sonnig bei 6 Grad**, am Abend zieht Regen auf. Nimm für den Heimweg eine Jacke mit.", "Tomorrow Hamburg will be **sunny at 6 degrees**, with rain in the evening. Take a jacket for the way home."), sources: [Source(title: "Wetter", url: "https://www.example.org/a"), Source(title: "DWD", url: "https://weather.example.com/b")]); await capsule("5-answer")
            s.pose(.confirm, text: L("Mail · Senden\n→ „Bin um acht da“ an Anna", "Mail · Send\n→ “I will be there at eight” to Anna")); await capsule("6-confirm")
            s.pose(.error, text: L("Home Assistant ist gerade nicht erreichbar.", "Home Assistant cannot be reached right now.")); await capsule("7-error")
            s.pose(.typing); await capsule("8-typing")
            for page in SettingsPage.allCases { await picture(SettingsView(app: d, page: page), NSSize(width: 760, height: 600), "settings-" + page.rawValue, wait: 1200) }
            exit(0)
        }
    }
}
