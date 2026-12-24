// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Testing
@testable import OpenSkyCore

/// Other people in the room, and work that leads nowhere.
struct RoomTests {
    @Test func understandsBeingSentAway() {
        for s in ["Hör auf zuzuhören", "Hör bitte auf zuzuhören.", "Hör auf mitzuhören", "Hör nicht mehr zu", "Du kannst aufhören zuzuhören", "Du brauchst nicht mehr zuhören", "Hör mir nicht mehr zu", "Stopp zuhören", "Geh schlafen", "Sei still", "Sei bitte ruhig", "Lass mich in Ruhe", "Das war nicht für dich", "Ich rede nicht mit dir", "Ich hab nicht mit dir geredet", "Nicht du", "Schon gut", "Stop listening", "Don't listen", "Not you", "I wasn't talking to you"] { #expect(TurnTaker.dismissal(s) == .pause, "\(s)") }
        for s in ["Mikrofon aus", "Mach das Mikrofon aus", "Schalte dein Mikrofon aus", "Schalt dich stumm", "Hör komplett auf zuzuhören", "Turn off your microphone"] { #expect(TurnTaker.dismissal(s) == .off, "\(s)") }
        for s in ["Leise", "Hör dir das an", "Hör auf", "Spiel Hörbücher", "Stell den Ton stumm", "Mach die Musik aus", "Mach den Mac aus", "Ich rede mit dir", "That was for you", "Schlafzimmer Licht aus", "Spiel Ruhe vor dem Sturm", "Bildschirm schlafen", "Mach leiser", "Mikrofon Einstellungen öffnen"] { #expect(TurnTaker.dismissal(s) == nil, "\(s)") }
        for s in ["Hör wieder zu", "Mikrofon an", "Mach das Mikrofon wieder an", "Start listening"] { #expect(TurnTaker.wantsListening(s), "\(s)") }
        #expect(!TurnTaker.wantsListening("Mikrofon aus"))
    }
    @Test func onlyRealAnswersRefuse() {
        for s in ["Nein", "nein lieber nicht", "mach das nicht", "Nein, das habe ich so nicht gemeint, lass es"] { #expect(Attention.consent(s) == false, "\(s)") }
        for s in ["Das habe ich dir doch gestern nicht gesagt", "Warte mal ich komme gleich zu dir runter"] { #expect(Attention.consent(s) == nil, "\(s)") }
    }
    /// A buzzing tone stands in for a voice.
    private func voice(_ hz: Double, _ gain: Double, rate: Double = 48_000) -> Voice? {
        var t = VoiceTrace(), at = 0.0; let n = Int(rate * 0.03)
        for b in 0..<30 {
            let x = (0..<n).map { i -> Float in let p = Double(b * n + i) / rate * hz * 2 * .pi; return Float(gain * (sin(p) + 0.6 * sin(2 * p) + 0.4 * sin(3 * p))) }
            at += 0.03; t.add(x, count: n, rate: rate, at: at)
        }
        return t.voice(from: 0, to: at)
    }
    @Test func tellsVoicesApart() throws {
        let me = try #require(voice(120, 0.1)); #expect(abs(me.pitch - 120) < 6)
        #expect(try !(#require(voice(135, 0.06))).isOther(than: me))
        #expect(try #require(voice(230, 0.1)).isOther(than: me))
        #expect(try #require(voice(120, 0.012)).isOther(than: me))
        #expect(try #require(voice(120, 0.1, rate: 16_000)).isOther(than: me) == false)
        #expect(VoiceTrace().voice(from: 0, to: 5) == nil)
    }
    @Test func distantTalkEndsTheSentence() {
        var l = Loudness()
        for _ in 0..<20 { l.add(db: -65, seconds: 0.03) }
        l.background = -40
        for _ in 0..<20 { l.add(db: -25, seconds: 0.03) }; #expect(l.silence == 0)
        for _ in 0..<20 { l.add(db: -46, seconds: 0.03) }; #expect(l.silence > 0.5)
        l.background = nil; l.add(db: -46, seconds: 0.03); #expect(l.silence == 0)
    }

    private func screen(_ text: String, stuck: Bool) -> Probe { Probe(name: "screen", parameters: ["type": "object"], body: { _ in var o = ToolOutput(text); o.stuck = stuck; return o }) }
    private func press(_ i: Int) -> Completion { call("screen", ["action": "act", "steps": [["do": "key", "key": .string("k\(i)")]]]) }
    @Test func stopsStepsWithoutEffect() async {
        let t = screen("Sent, but not confirmed.\nAPP Spiel\n1 button \"A\"", stuck: true)
        let a = Assistant(model: ScriptedModel((0..<40).map(press)), tools: [t])
        let r = await a.run("spiel weiter", app: FrontApp())
        #expect(r.kind == .failed); #expect(await t.runs.value == 6)
        #expect(await a.transcript().contains { $0.role == .tool && $0.text.contains("going in circles") })
    }
    @Test func stopsWalkingBackAndForth() async {
        let n = Box(0)
        let t = Probe(name: "screen", parameters: ["type": "object"], body: { _ in await n.change { $0 += 1 }; return ToolOutput("Done.\nAPP Spiel · WINDOW \(await n.value % 2)") })
        let r = await Assistant(model: ScriptedModel((0..<60).map(press)), tools: [t]).run("such das", app: FrontApp())
        #expect(r.kind == .failed); #expect((6..<14).contains(await t.runs.value))
    }
    @Test func longWorkWithProgressIsNotStopped() async {
        let n = Box(0)
        let t = Probe(name: "screen", parameters: ["type": "object"], body: { _ in await n.change { $0 += 1 }; return ToolOutput("Done.\nAPP Formular · WINDOW Seite \(await n.value)") })
        let r = await Assistant(model: ScriptedModel((0..<40).map(press) + [Completion(text: "Fertig.")]), tools: [t]).run("füll alles aus", app: FrontApp())
        #expect(r.text == "Fertig."); #expect(await t.runs.value == 40)
    }
    @Test func aSecondLookIsShort() async {
        let t = screen("APP Notizen\n1 button \"Neu\"", stuck: false), look = { call("screen", ["action": "look"]) }
        let a = Assistant(model: ScriptedModel([look(), look(), Completion(text: "Da.")]), tools: [t])
        _ = await a.run("was siehst du", app: FrontApp())
        #expect(await a.transcript().filter { $0.role == .tool }.map { $0.text.contains("unchanged") } == [false, true])
    }
}
