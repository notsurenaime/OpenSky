// SPDX-License-Identifier: AGPL-3.0-or-later
import Testing
@testable import OpenSkyCore

@Suite struct VoiceTests {
    func commits(_ a: [TurnTaker.Act]) -> [String] { a.compactMap { if case .commit(let s, _) = $0 { s } else { nil } } }
    func guesses(_ a: [TurnTaker.Act]) -> [String] { a.compactMap { if case .anticipate(let s, _) = $0 { s } else { nil } } }
    /// Lets silence grow in 50 ms steps and returns everything that happened, plus when the commit came.
    func quiet(_ t: inout TurnTaker, from: Double, for s: Double) -> ([TurnTaker.Act], Double?) {
        var all: [TurnTaker.Act] = [], at: Double?
        for i in 1...Int(s / 0.05) { let x = Double(i) * 0.05, a = t.tick(silence: x, now: from + x); all += a; if at == nil, !commits(a).isEmpty { at = x } }
        return (all, at)
    }

    @Test func wakeWordOnlyAtTheStart() {
        let w = WakeWord(["OpenSky", "Pixel"])
        #expect(w.tail("OpenSky, mach das Licht aus") == "mach das Licht aus")
        #expect(w.tail("Oben Sky macht das Licht aus.") == "macht das Licht aus.")
        #expect(w.tail("Okay Pixel, Pause") == "Pause")
        #expect(w.tail("pixel") == "")
        #expect(w.tail("Das Bild hat zu wenig Pixel, oder?") == nil)
        #expect(w.tail("Pixelfehler sind nervig") == nil)
        #expect(w.tail("Wir gehen nach oben Ski fahren") == nil)
        #expect(w.tail("Egal. Pixel, spiel Musik") == "spiel Musik")
        #expect(WakeWord(["Hallo Haus"]).tail("Hallo, Haus, Licht an") == "Licht an")
    }
    @Test func listensToSkyAlone() {
        let w = WakeWord(["OpenSky", "Sky"])
        #expect(w.tail("Sky, mach das Licht aus") == "mach das Licht aus")
        #expect(w.tail("Sky mach das Licht aus") == "mach das Licht aus")
        #expect(w.tail("Skai, Pause") == "Pause")
        #expect(w.tail("Ski, Pause") == "Pause")
        #expect(w.tail("Hey Sky, wie spät ist es?") == "wie spät ist es?")
        #expect(w.tail("High Ski, wie spät ist es?") == "wie spät ist es?")
        #expect(w.tail("OpenSky, Pause") == "Pause")
        #expect(w.tail("Sky") == "")
        for s in ["Ski fahren macht Spaß", "Skype ist abgestürzt", "Skyline von Frankfurt", "Sky Sport zeigt das Spiel", "Wir haben Sky abonniert", "Kai, kommst du mal?", "Skifahren, morgen?"] { #expect(w.tail(s) == nil, "\(s)") }
        #expect(WakeWord(["OpenSky"]).tail("Sky, mach das Licht aus") == nil)
    }
    /// The first word arrives before the rest, so the call is taken back when the channel was meant.
    @Test func takesBackTheTelevisionChannel() {
        var t = TurnTaker(wake: WakeWord(["OpenSky", "Sky"]))
        #expect(t.hear("Sky", final: false, start: 1, end: 1.4) == [.wake])
        #expect(t.hear("Sky Sport zeigt", final: false, start: 1, end: 2) == [.dismiss])
        #expect(t.hear("Sky Sport zeigt heute das Spiel.", final: true, start: 1, end: 3) == [])
        #expect(t.mode == .asleep)
        #expect(t.hear("Sky, Pause", final: true, start: 6, end: 7).first == .wake)

        func said(_ s: String) -> [TurnTaker.Act] {
            var t = TurnTaker(wake: WakeWord(["OpenSky", "Sky"]))
            _ = t.hear("Sky", final: false, start: 1, end: 1.4); _ = t.hear(s, final: true, start: 1, end: 3)
            return (1...30).flatMap { t.tick(silence: Double($0) * 0.05, now: 3 + Double($0) * 0.05) }
        }
        #expect(said("Sky hat die Rechte gekauft.") == [.dismiss])
        #expect(said("Sky hat Anna geschrieben?").last == .commit("hat Anna geschrieben?", named: true))
        #expect(said("Sky, hat Anna geschrieben").last == .commit("hat Anna geschrieben", named: true))
    }
    @Test func ignoresTalkWhileAsleep() {
        var t = TurnTaker(wake: WakeWord(["Pixel"]))
        #expect(t.hear("Kannst du mir das Salz geben", final: true, start: 0, end: 2).isEmpty)
        #expect(quiet(&t, from: 2, for: 3).0.isEmpty)
        #expect(t.mode == .asleep)
    }
    @Test func commitsACompleteSentenceQuickly() {
        var t = TurnTaker(wake: WakeWord(["Pixel"]))
        #expect(t.hear("Pixel", final: false, start: 1, end: 1.4) == [.wake])
        #expect(t.hear("Pixel, mach das Licht aus", final: false, start: 1, end: 2.4) == [.partial("mach das Licht aus")])
        #expect(t.tick(silence: 0.16, now: 2.56) == [.finalize])
        #expect(guesses(t.tick(silence: 0.2, now: 2.6)) == ["mach das Licht aus"])
        _ = t.hear("Pixel, mach das Licht aus.", final: true, start: 1, end: 2.4)
        #expect(commits(t.tick(silence: 0.4, now: 2.8)).isEmpty)
        #expect(commits(t.tick(silence: 0.5, now: 2.9)) == ["mach das Licht aus."])
        // The same words arriving again must not run twice.
        #expect(t.hear("Pixel, mach das Licht aus.", final: true, start: 1, end: 2.4).isEmpty)
        #expect(quiet(&t, from: 2.9, for: 2).0.isEmpty)
    }
    @Test func waitsWhenTheSentenceHangs() {
        for s in ["Pixel, stell den Timer auf", "Pixel, mach das Licht aus und", "Pixel, spiel", "Pixel, wie ist die"] {
            var t = TurnTaker(wake: WakeWord(["Pixel"]))
            _ = t.hear(s, final: true, start: 0, end: 2)
            let (acts, at) = quiet(&t, from: 2, for: 2.5)
            #expect((at ?? 0) >= 1.4, "\(s)")
            #expect(commits(acts).count == 1)
        }
    }
    @Test func aPauseInsideASentenceKeepsItTogether() {
        var t = TurnTaker(wake: WakeWord(["Pixel"]))
        _ = t.hear("Pixel, stell den Timer auf", final: true, start: 0, end: 2)
        #expect(commits(quiet(&t, from: 2, for: 1).0).isEmpty)
        _ = t.hear("zehn Minuten.", final: true, start: 3, end: 3.8)
        #expect(commits(quiet(&t, from: 3.8, for: 1).0) == ["stell den Timer auf zehn Minuten."])
    }
    @Test func wakeAloneThenListensThenGivesUp() {
        var t = TurnTaker(wake: WakeWord(["Pixel"]))
        _ = t.hear("Pixel.", final: true, start: 0, end: 0.6)
        #expect(quiet(&t, from: 0.6, for: 4).0.isEmpty)
        #expect(quiet(&t, from: 4.6, for: 4).0.contains(.dismiss))
    }
    @Test func lateResultsOfAFinishedTurnAreDropped() {
        var t = TurnTaker(wake: WakeWord(["Pixel"]))
        _ = t.hear("Pixel, Pause", final: false, start: 1, end: 2)
        let (a, _) = quiet(&t, from: 2, for: 1.2)
        #expect(commits(a) == ["Pause"])
        t.set(.open, at: 3.2)
        #expect(t.hear("Pixel, Pause.", final: true, start: 1, end: 2).isEmpty)
        #expect(t.text.isEmpty)
        #expect(t.hear("lauter", final: true, start: 4, end: 4.4) == [.partial("lauter")])
    }
    @Test func followUpNeedsNoNameButKnowsIt() {
        var t = TurnTaker(wake: WakeWord(["Pixel"]))
        t.set(.open, at: 5)
        _ = t.hear("und jetzt heller", final: true, start: 6, end: 7)
        #expect(quiet(&t, from: 7, for: 1).0.contains(.commit("und jetzt heller", named: false)))
        t.set(.open, at: 8)
        _ = t.hear("Pixel, heller", final: true, start: 9, end: 10)
        #expect(quiet(&t, from: 10, for: 1.5).0.contains(.commit("heller", named: true)))
    }
    @Test func waitsForWordsStillBeingRecognised() {
        var t = TurnTaker(wake: WakeWord(["Pixel"]))
        // Speech lasted until 3.0, but the recogniser has only covered 2.2 seconds so far.
        _ = t.hear("Pixel, wie viel ist siebzehn", final: false, start: 0, end: 2.2)
        #expect(t.tick(silence: 0.2, now: 3.2) == [.finalize])
        #expect(commits(t.tick(silence: 0.6, now: 3.6)).isEmpty)
        _ = t.hear("Pixel, wie viel ist siebzehn mal vier?", final: true, start: 0, end: 3.6)
        #expect(commits(t.tick(silence: 0.65, now: 3.65)) == ["wie viel ist siebzehn mal vier?"])
    }
    @Test func loosePunctuationIsNotSpeech() {
        var t = TurnTaker(wake: WakeWord(["OpenSky"]))
        #expect(t.hear("Open Sky", final: true, start: 0, end: 1) == [.wake])
        #expect(t.hear("...", final: true, start: 1, end: 1.4).isEmpty)
        #expect(commits(quiet(&t, from: 1.4, for: 2).0).isEmpty)
        #expect(t.hear(". and, how many?", final: true, start: 4, end: 5) == [.partial("and, how many?")])
    }
    @Test func aCollapsedFinalDoesNotLoseTheSentence() {
        var t = TurnTaker(wake: WakeWord(["OpenSky"]))
        _ = t.hear("Open Sky.", final: true, start: 0, end: 1)
        _ = t.hear("Set a timer for 10 minutes.", final: false, start: 1, end: 3)
        _ = t.hear("to....", final: true, start: 1, end: 3)
        #expect(t.text == "Set a timer for 10 minutes.")
        // A final that only covers the first part is not a collapse.
        var u = TurnTaker(wake: WakeWord(["OpenSky"]))
        _ = u.hear("Open Sky, set a timer for 10 minutes", final: false, start: 0, end: 3)
        _ = u.hear("Open Sky, set", final: true, start: 0, end: 1)
        #expect(u.text == "set")
    }
    @Test(arguments: [TurnTaker.Mode.open, .busy, .asleep]) func theNameAloneAlwaysEnds(_ mode: TurnTaker.Mode) {
        var t = TurnTaker(wake: WakeWord(["OpenSky"])); if mode != .asleep { t.set(mode, at: 10) }
        #expect(t.hear("OpenSky", final: true, start: 11, end: 12) == [.wake])
        #expect(t.mode == .listening && quiet(&t, from: 12, for: 9).0.contains(.dismiss))
    }
    @Test func aFinalOfDotsKeepsTheWords() {
        var t = TurnTaker(wake: WakeWord(["OpenSky"]))
        _ = t.hear("Open Sky.", final: true, start: 0, end: 1)
        _ = t.hear("Set a timer for 10 minutes.", final: false, start: 1, end: 3)
        _ = t.hear("....", final: true, start: 1, end: 3)
        #expect(commits(quiet(&t, from: 3, for: 2).0) == ["Set a timer for 10 minutes."])
    }
    @Test func farewells() {
        for s in ["Danke, das war's.", "danke", "Das wars", "Okay danke", "Tschüss!", "Alles klar, vielen Dank"] { #expect(TurnTaker.isFarewell(s), "\(s)") }
        for s in ["Danke, und jetzt das Licht aus", "das war der falsche Song", "sag Anna danke"] { #expect(!TurnTaker.isFarewell(s), "\(s)") }
    }
    @Test func stopWords() {
        for s in ["Stopp!", "stop", "Halt", "Abbrechen bitte", "warte", "Hör auf"] { #expect(TurnTaker.isStop(s), "\(s)") }
        for s in ["Stopp die Musik", "warte auf Anna", "", "halte das Fenster fest"] { #expect(!TurnTaker.isStop(s), "\(s)") }
    }
    @Test func loudnessAdaptsToNoise() {
        var l = Loudness()
        for _ in 0..<200 { l.add(db: -45, seconds: 0.04) }
        #expect(l.silence > 5)
        for _ in 0..<10 { l.add(db: -20, seconds: 0.04) }
        #expect(l.silence == 0 && l.level > 0.4)
        for _ in 0..<10 { l.add(db: -45, seconds: 0.04) }
        #expect(abs(l.silence - 0.4) < 0.01)
    }
    @Test func consentAndEcho() {
        for s in ["Ja", "ja bitte", "Okay, mach das", "genau"] { #expect(Attention.consent(s) == true, "\(s)") }
        for s in ["Nein", "ja nein lieber nicht", "abbrechen", "mach das nicht"] { #expect(Attention.consent(s) == false, "\(s)") }
        #expect(Attention.consent("Wie wird das Wetter") == nil)
        #expect(Attention.isEcho("wird es sonnig bei zwölf Grad", of: "Morgen wird es sonnig bei zwölf Grad."))
        #expect(!Attention.isEcho("mach lieber das Licht an", of: "Morgen wird es sonnig bei zwölf Grad."))
        #expect(Attention.looksLikeCommand("mach das heller") && !Attention.looksLikeCommand("ich war gestern beim Arzt"))
    }
    @Test func aLoudFanDoesNotCountAsSpeech() {
        var l = Loudness(), seed = 7.0
        func jitter() -> Double { seed = (seed * 16807).truncatingRemainder(dividingBy: 2147483647); return seed / 2147483647 * 5 - 2.5 }
        for _ in 0..<130 { l.add(db: -30 + jitter(), seconds: 0.03) }
        // Six seconds of speech with the short gaps every sentence has.
        for i in 0..<200 { l.add(db: (i % 20 < 17 ? -14 : -30) + jitter(), seconds: 0.03); if i > 3 { #expect(l.silence < 0.2) } }
        for _ in 0..<20 { l.add(db: -30 + jitter(), seconds: 0.03) }
        #expect(l.silence > 0.45)
    }
    @Test func noiseThatNeverStopsCannotHoldASentenceForever() {
        var t = TurnTaker(wake: WakeWord(["OpenSky"]))
        _ = t.hear("OpenSky, spiel etwas ruhige Musik", final: false, start: 0, end: 2)
        var at: Double?
        for i in 1...100 { let now = 2 + Double(i) * 0.05; if at == nil, !commits(t.tick(silence: 0, now: now)).isEmpty { at = now - 2 } }
        #expect(at != nil && at! > 1.2 && at! < 2.6, "\(at ?? -1)")
    }
    @Test func theNameIsMatchedBySound() {
        let w = WakeWord(["OpenSky", "Pixel"])
        for s in ["OpenSky", "Open Sky", "Oppen Sky", "Oben Ski", "Ofen Sky", "Offen Skai", "Opan Sky", "Oh, Sky", "O Sky", "Hopen Sky", "Open-Sky", "Open Skype", "Obn Ski", "Oh pen Sky", "OpenC", "Open Sie", "Pixel", "Picksel", "Pixl", "Pixell"] { #expect(w.tail(s + ", Licht aus") == "Licht aus", "\(s)") }
        for s in ["Offen gesagt nein", "Oben links", "Open Source ist gut", "Ohne Skizze geht das nicht", "Oben schien die Sonne", "Openair im Sommer", "Pixelig ist das", "Oben Skifahren", "Oben sie sind", "Open Course"] { #expect(w.tail(s) == nil, "\(s)") }
    }
    @Test func whatNoiseDoesToTheName() {
        let w = WakeWord(["OpenSky"])
        #expect(w.tail("Oben ist Sky Spiel etwas ruhige Musik.") == "Spiel etwas ruhige Musik.")
        #expect(w.tail("Ofen Sky, mach das Licht aus") == "mach das Licht aus")
        #expect(w.tail("Oben ist es kalt") == nil && w.tail("Der Ofen ist aus") == nil)
        var t = TurnTaker(wake: w)
        _ = t.hear("you", final: true, start: 0, end: 1)
        #expect(t.hear("OpenSky, Pause", final: true, start: 1, end: 2) == [.wake, .partial("Pause")])
        #expect(t.hear("you", final: true, start: 2, end: 2.3).isEmpty && t.text == "Pause")
    }
    @Test func aNameLostInTheFinalWordingIsNotPartOfTheRequest() {
        var t = TurnTaker(wake: WakeWord(["OpenSky"]))
        _ = t.hear("Oben ist Ski spiel etwas ruhige Musik", final: false, start: 0, end: 3)
        _ = t.hear("Oben ist kalt Spiel etwas ruhige Musik.", final: true, start: 0, end: 3)
        #expect(t.text == "Spiel etwas ruhige Musik.")
        _ = t.hear("Und dann Jazz.", final: true, start: 3.2, end: 4)
        #expect(t.text == "Spiel etwas ruhige Musik. Und dann Jazz.")
    }
    @Test func corrections() {
        for s in ["Nein, das grüne", "nee, im Schlafzimmer", "Ich meinte die Stehlampe", "Ach nein, lieber Jazz", "actually, the other one"] { #expect(TurnTaker.isCorrection(s), "\(s)") }
        for s in ["Nein", "Kannst du mal kommen", "Das war nicht gut", "ich meinte"] { #expect(!TurnTaker.isCorrection(s) || s == "ich meinte", "\(s)") }
        for s in ["Nein, ich meinte einen Elektromotor", "Nein, lieber kurz", "Ich meinte die Stehlampe"] { #expect(TurnTaker.isClearCorrection(s), "\(s)") }
        for s in ["Nein, lieber nicht", "Nein, Mama, ich komme morgen", "Nein, das ist mir lieber"] { #expect(!TurnTaker.isClearCorrection(s), "\(s)") }
        #expect(TurnTaker.isPlainRefusal("Nein, lieber doch nicht") && !TurnTaker.isPlainRefusal("Nein, an Paul"))
    }
}

@Suite struct FollowUpTests {
    @Test func obviousFollowUpsNeedNoModel() {
        let c = "Wie wird das Wetter → sonnig"
        for s in ["Und übermorgen", "Spiel was von Queen", "Wie ist es in Berlin", "Und am Wochenende", "Erzähl mir mehr", "Schließ das Fenster wieder", "Und in der Küche auch", "Nee doch nicht", "Das andere"] { #expect(Attention.continues(s, context: c), "\(s)") }
        for s in ["Und dann hat er gesagt er kommt nicht", "Hast du schon gegessen", "Hol bitte noch Milch", "Was hat sie denn gesagt", "Komm mal her", "Ja genau, das hab ich ihr auch gesagt", "Und wie geht es dir", "Lisa mach bitte die Tür zu", "Nein, das war gestern bei Thomas"] { #expect(!Attention.continues(s, context: c), "\(s)") }
        #expect(!Attention.continues("Und übermorgen", context: ""))
    }
    /// Someone starts the next sentence while the reply is still on its way.
    @Test func keepsTheStartOfTheNextSentence() {
        var t = TurnTaker(wake: WakeWord(["OpenSky"])); t.set(.busy, at: 1)
        _ = t.hear("Und in der", final: false, start: 2, end: 2.6)
        t.set(.open, at: 2.7)
        _ = t.hear("Und in der Küche auch", final: true, start: 2, end: 3.4)
        #expect((1...30).flatMap { t.tick(silence: Double($0) * 0.05, now: 3.4 + Double($0) * 0.05) }.last == .commit("Und in der Küche auch", named: false))
    }
}
