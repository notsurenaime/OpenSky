// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import Foundation
import ScreenCaptureKit
import Vision

/// Takes pictures of windows and screens, and reads text from them on this Mac.
enum Sight {
    /// Never asks for permission by itself.
    static var allowed: Bool { CGPreflightScreenCaptureAccess() }

    private static func content() async throws -> SCShareableContent { try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) }
    /// The first window of an app in front-to-back order that is large enough to work in.
    private static func main(_ pid: pid_t, _ c: SCShareableContent) -> SCWindow? {
        c.windows.first { $0.owningApplication?.processID == pid && $0.windowLayer == 0 && $0.frame.width > 120 && $0.frame.height > 80 }
    }
    private static func setup(_ size: CGSize, _ limit: CGFloat) -> SCStreamConfiguration {
        let c = SCStreamConfiguration(), scale = min(2, limit / max(size.width, size.height, 1))
        c.width = Int(size.width * scale); c.height = Int(size.height * scale); c.showsCursor = false; c.ignoreShadowsSingleWindow = true
        return c
    }
    static func window(pid: pid_t, limit: CGFloat = 2600) async -> (CGImage, CGRect)? {
        guard allowed, let c = try? await content(), let w = main(pid, c),
              let image = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: w), configuration: setup(w.frame.size, limit)) else { return nil }
        return (image, w.frame)
    }
    /// The screen the front window is on. OpenSky itself is never in the picture, and neither are the apps `hiding` names.
    static func screen(pid: pid_t, limit: CGFloat, hiding: (String) -> Bool = { _ in false }) async -> CGImage? {
        guard allowed, let c = try? await content() else { return nil }
        let center = main(pid, c).map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) }
        guard let d = c.displays.first(where: { d in center.map { d.frame.contains($0) } ?? (d.displayID == CGMainDisplayID()) }) ?? c.displays.first else { return nil }
        let own = ProcessInfo.processInfo.processIdentifier, out = c.applications.filter { $0.processID == own || hiding($0.applicationName) }
        return try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: d, excludingApplications: out, exceptingWindows: []), configuration: setup(d.frame.size, limit))
    }

    /// For apps that do not describe their controls (games, remote desktops, canvases). This picture stays on the Mac and is dropped.
    static func read(pid: pid_t) async -> [UINode] {
        guard let (image, frame) = await window(pid: pid) else { return [] }
        return await text(in: image, frame: frame)
    }
    /// `frame` is where the picture sits on screen, measured from the top left.
    static func text(in image: CGImage, frame: CGRect) async -> [UINode] {
        var r = RecognizeTextRequest()
        r.recognitionLevel = .accurate; r.usesLanguageCorrection = false
        r.recognitionLanguages = [Locale.Language(identifier: "de-DE"), Locale.Language(identifier: "en-US")]
        guard let found = try? await r.perform(on: image) else { return [] }
        return found.prefix(220).enumerated().compactMap { i, o in
            guard let t = o.topCandidates(1).first, t.confidence > 0.3 else { return nil }
            let b = o.boundingBox.cgRect
            let f = CGRect(x: frame.minX + b.minX * frame.width, y: frame.minY + (1 - b.maxY) * frame.height, width: b.width * frame.width, height: b.height * frame.height)
            var node = UINode(id: 9000 + i, role: "seen", label: t.string, frame: f, actions: ["click"], page: false)
            node.confidence = t.confidence
            return node
        }
    }
}
