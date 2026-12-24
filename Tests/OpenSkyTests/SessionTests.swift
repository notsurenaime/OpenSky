// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import Testing
@testable import OpenSky
@testable import OpenSkyCore

private actor Script: ChatModel {
    var replies: [Completion]; let delay: Duration
    init(_ r: [Completion], _ d: Duration = .zero) { replies = r; delay = d }
    func complete(_ m: [Message], tools: JSON, onText: (@Sendable (String) -> Void)?) async throws -> Completion { try await Task.sleep(for: delay); return replies.isEmpty ? Completion(text: "leer") : replies.removeFirst() }
    func warm() async {}
}
private struct Step: Tool {
    let name = "probe", summary = "x", parameters: JSON = ["type": "object"]; var asks = false
    func risk(_ a: JSON) async -> Risk { asks ? .confirm("Senden\nan Anna") : .routine }
    func run(_ a: JSON, _ c: ToolContext) async throws -> ToolOutput { .done("fertig") }
}
private let use = Completion(calls: [ToolCall(id: "a", name: "probe", arguments: "{}")])

/// The conversation as the person sees it. No microphone, no window, no network.
@MainActor @Suite(.serialized) struct SessionTests {
    private func session(_ r: [Completion], _ d: Duration = .zero, asks: Bool = false) -> Session { _ = NSApplication.shared; return Session(engine: Engine(model: Script(r, d), extra: [Step(asks: asks)])) }
    private func wait(_ s: Double = 6, _ ok: () -> Bool) async -> Bool { for _ in 0..<Int(s * 50) { if ok() { return true }; try? await Task.sleep(for: .milliseconds(20)) }; return ok() }

    @Test func aQuestionStopsListeningAfterAWhile() async {
        Session.answerTime = 0.5; defer { Session.answerTime = 14 }
        let s = session([Completion(text: "Welche Lampe?")]); s.submit("mach an", overheard: false)
        #expect(await wait { s.phase == .answer && s.open }); #expect(await wait { s.phase == .idle && !s.open })
    }
    @Test func doneDisappearsAfterHovering() async {
        let s = session([use]); s.hovering = true; s.submit("mach an", overheard: false)
        #expect(await wait { s.phase == .done }); try? await Task.sleep(for: .seconds(2)); #expect(s.phase == .done)
        s.hovering = false; #expect(await wait { s.phase == .idle })
    }
    @Test func typingIsNotOverwritten() async {
        let s = session([Completion(text: "Es ist drei Uhr.")], .milliseconds(300)); s.submit("wie spät", overheard: false)
        try? await Task.sleep(for: .milliseconds(80)); s.beginTyping(); s.draft = "neu"
        try? await Task.sleep(for: .milliseconds(700)); #expect(s.phase == .typing && s.draft == "neu" && s.text.isEmpty)
    }
    @Test func theShortcutNeverApproves() async {
        let s = session([use], asks: true); var got: Reply?; s.onReply = { got = $0 }
        s.submit("schick das", overheard: false); #expect(await wait { s.phase == .confirm })
        s.toggle(); #expect(s.phase == .idle); try? await Task.sleep(for: .milliseconds(200)); #expect(got?.kind != .done)
    }
    @Test func theButtonApproves() async {
        let s = session([use], asks: true); s.submit("schick das", overheard: false)
        #expect(await wait { s.phase == .confirm }); s.answerConsent(true); #expect(await wait { s.phase == .done && s.text == "fertig" })
    }
    @Test func theNameAlwaysGetsAReaction() async {
        let silent = Completion(calls: [ToolCall(id: "a", name: "stay_silent", arguments: "{}")])
        let s = session([silent, silent]); s.submit("wollemops", overheard: false); #expect(await wait { s.phase == .answer && !s.text.isEmpty })
        let o = session([silent]); o.submit("wollemops", overheard: true); #expect(await wait { o.phase == .idle })
    }
}
