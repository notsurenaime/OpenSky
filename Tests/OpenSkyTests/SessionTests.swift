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
    @Test func aTestStartsMarksAndEnds() async {
        defer { Settings.update { $0.testUntil = 0 } }
        let s = session([use], .milliseconds(200))
        s.test(.start); #expect(Trace.testing && s.phase == .done && s.open)
        // A mark in the middle of a request does not stop it.
        s.submit("mach an", overheard: false); s.test(.wrong("zu langsam")); #expect(s.phase == .thinking)
        #expect(await wait { s.phase == .done && s.text == "fertig" })
        s.test(.stop); #expect(!Trace.testing)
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
    /// Far away from every screen, so nothing is drawn during tests.
    private struct Window: Desktop {
        final class Log: @unchecked Sendable { private let l = NSLock(); private var a: [ScreenTool.Step] = []; func add(_ s: ScreenTool.Step) { l.withLock { a.append(s) } }; var all: [ScreenTool.Step] { l.withLock { a } } }
        let log = Log()
        func front() async -> FrontApp { FrontApp(name: "Safari", pid: 7) }
        func window(_ a: FrontApp) async -> Int { 1 }
        func snapshot(_ a: FrontApp) async throws -> UISnapshot {
            func n(_ i: Int, _ t: String) -> UINode { UINode(id: i, role: "button", label: t, frame: CGRect(x: -90_000, y: -90_000 + i * 60, width: 100, height: 20), actions: ["press"]) }
            return UISnapshot(app: "Safari", window: log.all.isEmpty ? "A" : "B", nodes: [n(1, "Eins"), n(2, "Zwei"), n(3, "Jetzt kaufen"), n(4, "Vier")], place: 1)
        }
        func perform(_ s: ScreenTool.Step, on n: UINode?) async -> Bool { log.add(s); return true }
    }
    private func numbers() -> (Session, Window) { _ = NSApplication.shared; let w = Window(); return (Session(engine: Engine(model: Script([]), desktop: w)), w) }
    @Test func numbersAreShownAndChosenWithoutAModel() async {
        let (s, w) = numbers(); s.submit("Zeig mir die Nummern", overheard: false)
        #expect(await wait { s.phase == .done && s.board.visible && s.open })
        s.listener.onAct(.commit("Klick auf die zwei.", named: false))
        #expect(await wait { s.phase == .done && s.text == "Zwei" }); #expect(w.log.all == [.press(2)] && !s.board.visible)
    }
    @Test func aRiskyNumberStillAsks() async {
        let (s, w) = numbers(); s.submit("Zeig Nummern", overheard: false); #expect(await wait { s.board.visible && s.phase == .done })
        // The shortcut must not take the numbers away before one can be said.
        s.beginListening(); #expect(s.board.visible)
        s.submit("Nummer 3", overheard: false); #expect(await wait { s.phase == .confirm && s.text.contains("Jetzt kaufen") }); #expect(w.log.all.isEmpty)
        s.answerConsent(false); #expect(await wait { s.phase != .confirm && s.phase != .thinking }); #expect(w.log.all.isEmpty)
    }
    @Test func aNumberThatIsNotThereDoesNothing() async {
        let (s, w) = numbers(); s.submit("Zeig Nummern", overheard: false); #expect(await wait { s.board.visible && s.phase == .done })
        s.submit("Klick 9", overheard: false); #expect(await wait { s.phase == .answer }); #expect(w.log.all.isEmpty)
        s.cancel(); #expect(!s.board.visible)
    }
    @Test func refusingWithACorrectionStartsAgain() async {
        let s = session([use, Completion(text: "Gut, an Paul.")], asks: true); s.submit("schick das an Anna", overheard: false)
        #expect(await wait { s.phase == .confirm }); s.listener.onAct(.commit("Nein, an Paul", named: false))
        #expect(await wait { s.phase == .answer && s.text == "Gut, an Paul." }); #expect(s.heard == "Nein, an Paul")
        let t = session([use, Completion(text: "leer")], asks: true); t.submit("schick das", overheard: false)
        #expect(await wait { t.phase == .confirm }); t.listener.onAct(.commit("Nein, lieber doch nicht", named: false))
        #expect(await wait { t.phase == .done }); #expect(t.heard == "schick das")
    }
    private var silent: Completion { Completion(calls: [ToolCall(id: "a", name: "stay_silent", arguments: "{}")]) }
    /// Talk in the room used to restart the twenty seconds with every sentence.
    @Test func backgroundTalkDoesNotKeepItListening() async {
        Session.followTime = 1.2; Session.addressed = { _, _ in true }; defer { Session.followTime = 20; Session.addressed = nil }
        let s = session([use] + Array(repeating: silent, count: 9)); s.submit("mach an", overheard: false)
        #expect(await wait { s.phase == .done && s.open }); let start = Date()
        for _ in 0..<2 { s.listener.onAct(.commit("Hast du das gesehen", named: false)); try? await Task.sleep(for: .milliseconds(300)) }
        #expect(await wait { !s.open }); #expect(Date().timeIntervalSince(start) < 2)
    }
    @Test func threeForeignSentencesEndTheConversation() async {
        Session.addressed = { _, _ in false }; defer { Session.addressed = nil }
        let s = session([use]); s.submit("mach an", overheard: false); #expect(await wait { s.phase == .done && s.open })
        for i in 0..<3 { #expect(s.open); s.listener.onAct(.commit("Satz \(i) an jemand anderen", named: false)); try? await Task.sleep(for: .milliseconds(80)) }
        #expect(!s.open)
    }
    @Test func notUnderstandingAsksOnlyOnce() async {
        let s = session([silent, silent]); s.submit("wollemops", overheard: false); #expect(await wait { s.phase == .answer })
        s.listener.onAct(.commit("und dann kam der Bus", named: false)); #expect(await wait { s.phase == .idle })
    }
    @Test func stopListeningEndsTheConversation() async {
        for (words, named) in [("Hör auf zuzuhören.", false), ("Hör auf zuzuhören", true), ("Das war nicht für dich", false)] {
            let s = session([use]); s.submit("mach an", overheard: false); #expect(await wait { s.phase == .done && s.open })
            s.listener.onAct(.commit(words, named: named)); #expect(!s.open && s.phase == .done, "\(words)"); #expect(await wait { s.phase == .idle && !s.open })
        }
        // It also ends a running request, and a question counts as refused.
        let s = session([use], asks: true); s.submit("schick das", overheard: false); #expect(await wait { s.phase == .confirm })
        s.listener.onAct(.commit("Hör auf zuzuhören", named: false)); try? await Task.sleep(for: .milliseconds(100)); #expect(s.text != "fertig" && !s.open)
    }
    @Test func roomTalkDoesNotAnswerAQuestion() async {
        let s = session([use], asks: true); s.submit("schick das", overheard: false); #expect(await wait { s.phase == .confirm })
        s.listener.onAct(.commit("Das hat er mir aber gestern gar nicht so erzählt", named: false)); #expect(s.phase == .confirm)
        s.answerConsent(false)
    }
    @Test func aCorrectionReplacesTheRunningRequest() async {
        Session.addressed = { s, _ in !s.contains("Mama") }; defer { Session.addressed = nil }
        let s = session([Completion(text: "rot"), Completion(text: "grün")], .milliseconds(400)); s.submit("mach das rote Licht an", overheard: false)
        try? await Task.sleep(for: .milliseconds(60))
        s.listener.onAct(.commit("Nein, Mama kommt später", named: false)); s.listener.onAct(.commit("Kannst du mal kommen", named: false))
        try? await Task.sleep(for: .milliseconds(60)); #expect(s.heard == "mach das rote Licht an")
        s.listener.onAct(.commit("Nein, das grüne", named: false))
        #expect(await wait { s.heard == "Nein, das grüne" }); #expect(await wait { s.phase == .answer })
    }
}
