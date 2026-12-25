// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import Foundation
import Testing
@testable import OpenSkyCore

private func paint(_ w: Int = 400, _ h: Int = 200) -> CGImage {
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w / 2, height: h))
    return c.makeImage()!
}
private func size(_ link: String?) -> CGSize {
    guard let link, let d = Data(base64Encoded: String(link.split(separator: ",").last ?? "")), let r = NSBitmapImageRep(data: d) else { return .zero }
    return CGSize(width: r.pixelsWide, height: r.pixelsHigh)
}
private actor FakeCamera: Camera {
    var may = true, asked = 0, copied: Data?, clip: CGImage?, open = true, hid: Bool?
    let place: URL
    init(_ p: URL = FileManager.default.temporaryDirectory) { place = p }
    func allowed() -> Bool { may }
    func ask() { asked += 1 }
    func window(_ a: FrontApp, limit: Int) -> CGImage? { open ? paint() : nil }
    func screen(_ a: FrontApp, limit: Int, hideSecrets: Bool) -> CGImage? { hid = hideSecrets; return paint(3000, 2000) }
    func clipboard() throws -> CGImage? { clip }
    func copy(_ d: Data) { copied = d }
    func folder() -> URL { place }
    func set(may m: Bool = true, open o: Bool = true, clip c: CGImage? = nil) { may = m; open = o; clip = c }
}
private func folder() throws -> URL {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent("sky-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u
}

@Suite struct PictureTests {
    let app = FrontApp(name: "Vorschau", pid: 7)

    @Test func theModelGetsThePictureItself() async throws {
        let m = ScriptedModel([call("picture", ["action": "see"]), Completion(text: "Ein rotes Rechteck.")])
        let a = Assistant(model: m, tools: [PictureTool(FakeCamera()) { [app] in app }])
        let r = await a.run("Was siehst du?", app: app)
        #expect(r.kind == .answer)
        let sent = try #require(await m.asked.last?.last)
        #expect(sent.role == .tool && sent.image?.hasPrefix("data:image/jpeg;base64,") == true)
        #expect(sent.json["content"][1]["image_url"]["url"].string == sent.image && sent.json["tool_call_id"].string != nil)
    }
    @Test func picturesFadeInsteadOfSlowingEveryRequest() async throws {
        let m = ScriptedModel([call("picture", ["action": "see"]), Completion(text: "Rot."), Completion(text: "Links."), Completion(text: "Ja."), Completion(text: "Fünf.")])
        let a = Assistant(model: m, tools: [PictureTool(FakeCamera()) { [app] in app }])
        for s in ["Was siehst du?", "Und links?", "Sicher?", "Was ist zwei plus drei?"] { _ = await a.run(s, app: app) }
        #expect(await m.asked.map { $0.count { $0.image != nil } } == [0, 1, 1, 1, 0])
    }
    @Test func onlyTheNewestPictureStays() async throws {
        let m = ScriptedModel([call("picture", ["action": "see"]), call("picture", ["action": "see", "of": "screen"]), Completion(text: "Fertig.")])
        _ = await Assistant(model: m, tools: [PictureTool(FakeCamera()) { [app] in app }]).run("Vergleiche", app: app)
        #expect(await m.asked.last?.count { $0.image != nil } == 1)
        #expect(await m.asked.last?.last?.image != nil)
    }
    @Test func aRefusedPictureDoesNotBreakTheNextRequest() async throws {
        actor Blind: ChatModel {
            var n = 0, later: [Message] = []
            func complete(_ m: [Message], tools: JSON, onText: (@Sendable (String) -> Void)?) async throws -> Completion {
                n += 1
                if n == 1 { return call("picture", ["action": "see"]) }
                if m.contains(where: { $0.image != nil }) { throw SkyError("keine Bilder", .auth) }
                later = m; return Completion(text: "Hallo.")
            }
            func warm() async {}
        }
        let a = Assistant(model: Blind(), tools: [PictureTool(FakeCamera()) { [app] in app }])
        #expect(await a.run("Was siehst du?", app: app).kind == .failed)
        #expect(await a.run("Hallo", app: app).text == "Hallo.")
    }
    @Test func aScreenshotIsSavedAndCopied() async throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let c = FakeCamera(dir), t = PictureTool(c) { [app] in app }
        for _ in 0..<2 { #expect(try await t.run(["action": "take"], ToolContext()).final) }
        let files = Picture.newest(in: dir)
        #expect(files.count == 2 && files.allSatisfy { $0.pathExtension == "png" })
        #expect(await c.copied != nil); #expect(await c.hid == false)
    }
    @Test func anUnwritableFolderStillLeavesTheClipboard() async throws {
        let c = FakeCamera(URL(fileURLWithPath: "/nirgendwo")), r = try await PictureTool(c) { [app] in app }.run(["action": "take"], ToolContext())
        #expect(r.final && r.text.contains("could not be saved")); #expect(await c.copied != nil)
    }
    @Test func aMissingPermissionIsAskedForAndExplained() async throws {
        let c = FakeCamera(); await c.set(may: false)
        do { _ = try await PictureTool(c) { [app] in app }.run(["action": "see"], ToolContext()); Issue.record("kein Fehler") } catch let e as SkyError { #expect(e.kind == .auth) }
        #expect(await c.asked == 1)
    }
    @Test func passwordManagersAreNotLookedAt() async throws {
        let c = FakeCamera()
        for n in ["Passwörter", "1Password", "Bitwarden", "Schlüsselbundverwaltung"] {
            await #expect(throws: SkyError.self) { try await PictureTool(c) { FrontApp(name: n, pid: 7) }.run(["action": "see"], ToolContext()) }
        }
        _ = try await PictureTool(c) { [app] in app }.run(["action": "see", "of": "screen"], ToolContext())
        #expect(await c.hid == true)
        #expect(!PictureTool.keepsSecrets("Safari"))
    }
    @Test func withoutAWindowTheScreenIsShown() async throws {
        let c = FakeCamera(); await c.set(open: false)
        let r = try await PictureTool(c) { [app] in app }.run(["action": "see"], ToolContext())
        #expect(r.text.contains("whole screen")); #expect(size(r.image) == CGSize(width: 1800, height: 1200))
    }
    @Test func theClipboard() async throws {
        let c = FakeCamera(), t = PictureTool(c) { [app] in app }
        #expect(try await t.run(["action": "see", "of": "clipboard"], ToolContext()).image == nil)
        await c.set(clip: paint())
        #expect(try await t.run(["action": "see", "of": "clipboard"], ToolContext()).image != nil)
    }
    @Test func filesFoldersAndMisheardNames() throws {
        let home = try folder(), d = home.appendingPathComponent("Downloads"); defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let png = try #require(Picture.data(paint(), .png))
        for n in ["alt.png", "Urlaub Kreta.png"] { try png.write(to: d.appendingPathComponent(n)); Thread.sleep(forTimeInterval: 0.02) }
        try Data("x".utf8).write(to: d.appendingPathComponent("notiz.txt")); try png.write(to: d.appendingPathComponent(".geheim.png"))
        #expect(try Picture.find("~/Downloads", home: home).lastPathComponent == "Urlaub Kreta.png")
        #expect(try Picture.find("~/Downloads/kreta.jpg", home: home).lastPathComponent == "Urlaub Kreta.png")
        for p in ["~/Downloads/notiz.txt", "~/Downloads/.geheim.png", "~/.ssh/id.png", "~/Downloads/fehlt.png"] { #expect(throws: SkyError.self, "\(p)") { try Picture.find(p, home: home) } }
    }
    @Test func bigPicturesShrinkAndClearOnesTurnWhite() throws {
        #expect(size(Picture.link(paint(6000, 3000))) == CGSize(width: 1800, height: 900)); #expect(size(Picture.link(paint())) == CGSize(width: 400, height: 200))
        let d = try #require(Data(base64Encoded: String(Picture.link(paint())!.split(separator: ",").last!))), r = try #require(NSBitmapImageRep(data: d))
        #expect(r.colorAt(x: 380, y: 100)!.greenComponent > 0.95 && r.colorAt(x: 20, y: 100)!.greenComponent < 0.2)
    }
    @Test func aServicesPictureArrives() async throws {
        let f = FakeMCP([["name": "mac_bild", "annotations": ["readOnlyHint": true], "inputSchema": ["type": "object", "properties": [:]]]])
        let b = try #require(Picture.data(paint(), .png)).base64EncodedString()
        f.answer = { _, _ in ["content": [["type": "text", "text": "{}"], ["type": "image", "mimeType": "image/png", "data": .string(b)]]] }
        let r = try await MCPClient(ServerConfig(id: "x", command: "/x"), transport: { _ in f }).call("mac_bild", [:])
        #expect(size(r.image) == CGSize(width: 400, height: 200))
    }
    @Test func aVisualLookShowsTheWindow() async throws {
        let d = FakeDesktop(UISnapshot(app: "Spiel", nodes: [])), t = ScreenTool(d); await d.show("data:x")
        #expect(try await t.run(["action": "look", "visual": true], ToolContext()).image == "data:x")
        #expect(try await t.run(["action": "look"], ToolContext()).image == nil)
    }
}

@Suite struct PatienceTests {
    @Test func aFilmDoesNotHoldUpAStep() async throws {
        let d = FakeDesktop(EffectTests.window), t = ScreenTool(d)
        await d.watch { n, s in s.nodes[3].label = "Bild \(n)"; Thread.sleep(forTimeInterval: 0.35) }
        _ = try await t.run(["action": "look"], ToolContext())
        let c = Stopwatch()
        _ = try await t.run(["action": "act", "steps": [["do": "press", "id": 2]]], ToolContext())
        #expect(c.ms < 5000)
    }
    @Test func waitingForATextThatNeverComesEndsEarly() async throws {
        let t = ScreenTool(FakeDesktop(EffectTests.window)), c = Stopwatch()
        _ = try await t.run(["action": "look"], ToolContext())
        _ = try await t.run(["action": "act", "steps": [["do": "wait", "text": "gibt es nicht", "seconds": 15]]], ToolContext())
        #expect(c.ms < 7000)
    }
}
