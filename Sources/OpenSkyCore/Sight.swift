// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import Foundation
import ScreenCaptureKit
import Vision

/// Reads text from the picture of a window, for apps that do not describe their controls (games, remote desktops, canvases).
/// The picture stays in memory, is read on this Mac and then dropped. It is never sent anywhere.
enum Sight {
    /// Never asks for permission by itself.
    static var allowed: Bool { CGPreflightScreenCaptureAccess() }

    static func read(pid: pid_t) async -> [UINode] {
        guard allowed, let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else { return [] }
        // The first window of an app in front-to-back order that is large enough to work in.
        guard let w = content.windows.first(where: { $0.owningApplication?.processID == pid && $0.windowLayer == 0 && $0.frame.width > 120 && $0.frame.height > 80 }) else { return [] }
        let c = SCStreamConfiguration(), scale = min(2, 2600 / max(w.frame.width, w.frame.height))
        c.width = Int(w.frame.width * scale); c.height = Int(w.frame.height * scale); c.showsCursor = false; c.ignoreShadowsSingleWindow = true
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: w), configuration: c) else { return [] }
        return await text(in: image, frame: w.frame)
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
            return UINode(id: 9000 + i, role: "seen", label: t.string, frame: f, actions: ["click"], page: false)
        }
    }
}
