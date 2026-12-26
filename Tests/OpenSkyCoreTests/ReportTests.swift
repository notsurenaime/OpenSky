// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Testing
@testable import OpenSkyCore

@Suite struct ReportTests {
    @Test func testCommands() {
        func t(_ s: String, _ on: Bool = true) -> TurnTaker.Test? { TurnTaker.test(s, running: on) }
        for s in ["Starte den Testmodus", "starrte den Testmodus", "Test starten", "Testmodus an", "Sky, starte bitte den Test Modus.", "Schalte den Testmodus ein", "start test mode"] { #expect(t(s, false) == .start, "\(s)") }
        for s in ["Beende den Testmodus", "Testmodus aus", "Schalte den Testmodus aus", "stop test mode"] { #expect(t(s) == .stop, "\(s)") }
        for s in ["Das war falsch", "Fehler", "Merk dir den Fehler", "Markiere das als Fehler"] { #expect(t(s) == .wrong(""), "\(s)") }
        #expect(t("Fehler, du hast das falsche Licht genommen") == .wrong("du hast das falsche licht genommen"))
    }
    @Test func ordinarySentencesStayOrdinary() {
        for s in ["Das war falsch", "Fehler, falsches Lied"] { #expect(TurnTaker.test(s, running: false) == nil, "\(s)") }
        for s in ["Was ist ein Testmodus", "Welcher Fehler steht da", "Nein, das war das falsche Licht", "Mach das Licht an", "Teste das Mikrofon"] { #expect(TurnTaker.test(s, running: true) == nil, "\(s)") }
    }
    @Test func theReportShowsWhatHappenedBeforeAMark() {
        let e: [JSON] = [
            ["event": "voice", "time": "2026-12-26T10:00:01.000", "named": true, "words": 4, "room_db": -60],
            ["event": "tool", "time": "2026-12-26T10:00:02.000", "tool": "home", "action": "on", "ms": 60, "ok": true, "run": 1],
            ["event": "turn", "time": "2026-12-26T10:00:02.100", "kind": "done", "since_speech_ms": 5000, "calls": 1, "run": 1],
            ["event": "other_voice", "time": "2026-12-26T10:00:05.000", "quieter_db": 17, "semitones": 2],
            ["event": "marked", "time": "2026-12-26T10:00:08.000"]]
        let d: [JSON] = [["event": "heard", "time": "2026-12-26T10:00:01.100", "text": "mach die Lampe an"], ["event": "marked", "time": "2026-12-26T10:00:08.010", "note": "falsches licht"]]
        let r = Report.text(events: e, dialog: d)
        for s in ["falsches licht", "mach die Lampe an", "home on 60", "als fremd verworfen 1", "quieter_db=17", "langsam: 12-26 10:00:02"] { #expect(r.contains(s), "\(s)\n\(r)") }
        #expect(Report.text(events: [], dialog: []).contains("Keine"))
    }
    @Test func wordsAreWrittenOnlyDuringATest() {
        #expect(!Trace.testing)
        let old = SettingsFile(); #expect(old.testUntil == 0 && !old.journal)
    }
}
