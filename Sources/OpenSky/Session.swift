// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import Observation
import OpenSkyCore

/// Runs the conversation: who talks, what is shown and when it ends.
@MainActor @Observable final class Session {
    enum Phase: Equatable { case idle, listening, typing, thinking, confirm, answer, done, error }
    private(set) var phase: Phase = .idle
    private(set) var heard = ""
    private(set) var text = ""
    private(set) var sources: [Source] = []
    /// A follow-up needs no name for a moment after each reply.
    private(set) var open = false
    private(set) var speaking = false
    private(set) var mic: Listener.State = .off
    private(set) var timerRinging: SkyTimer?
    var draft = ""
    var hovering = false { didSet { if !hovering, oldValue, Self.passing.contains(phase) { rest(after: 1.6) } } }

    /// Phases that end by themselves.
    private static let passing: [Phase] = [.answer, .done, .error]
    @ObservationIgnored let engine: Engine
    @ObservationIgnored let listener = Listener()
    @ObservationIgnored let level = LevelBox()
    @ObservationIgnored private let pointer = Pointer()
    @ObservationIgnored private let speaker = Speaker()
    @ObservationIgnored let board = NumberBoard()
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var run = 0
    @ObservationIgnored private var restTimer: DispatchWorkItem?
    @ObservationIgnored private var openTimer: DispatchWorkItem?
    @ObservationIgnored private var consent: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var gate: (String, Task<Bool, Never>)?
    @ObservationIgnored private var last = ""
    /// Said while a request was still running.
    @ObservationIgnored private var next: String?
    /// End of speech for the running request, to measure what the person actually waits.
    @ObservationIgnored private var spokenAt: Date?
    @ObservationIgnored private var firstText: Int?
    @ObservationIgnored private var voiceEnded = Date.distantPast
    /// OpenSky asked something, so the next sentence is the answer.
    @ObservationIgnored private var expecting = false
    /// Sentences in a row that were meant for somebody else. A busy room ends the conversation.
    @ObservationIgnored private var chatter = 0
    @ObservationIgnored private var openUntil = Date.distantPast
    @ObservationIgnored private var openedAt = Date.distantPast
    @ObservationIgnored private var startedAt = Date.distantPast
    static var answerTime = 14.0
    @ObservationIgnored private var front: Task<FrontApp, Never>?
    @ObservationIgnored private var bell: NSSound?
    /// Set by automated tests to observe finished turns.
    @ObservationIgnored var onReply: (Reply) -> Void = { _ in }

    init(engine: Engine) {
        self.engine = engine
        listener.onAct = { [weak self] a in MainActor.assumeIsolated { self?.act(a) } }
        listener.onLevel = { [weak self] v in MainActor.assumeIsolated { self?.level.hear(v) } }
        listener.onState = { [weak self] s in MainActor.assumeIsolated { self?.mic = s; if s != .on, self?.phase == .listening, s != .starting { self?.fail(Self.explain(s)) } } }
        speaker.onChange = { [weak self] on in MainActor.assumeIsolated { self?.voiceChanged(on) } }
        Task { [weak self, engine] in await engine.timers.start { t in Task { @MainActor in self?.ring(t) } } }
    }
    /// Set only when the microphone is allowed but does not work.
    static func trouble(_ s: Listener.State) -> String? { switch s { case .silent, .failed: explain(s); default: nil } }
    static func explain(_ s: Listener.State) -> String {
        switch s {
        case .silent: L("Das Mikrofon liefert nur Stille. Ist es stummgeschaltet oder der Deckel zu?", "The microphone only delivers silence. Is it muted or the lid closed?")
        case .denied: L("Das Mikrofon ist nicht freigegeben.", "Microphone access is off.")
        case .failed(let t): L("Mikrofon: ", "Microphone: ") + t
        default: L("Das Mikrofon ist aus.", "The microphone is off.")
        }
    }

    private func voiceChanged(_ on: Bool) {
        speaking = on
        guard !on else { return }
        voiceEnded = Date()
        if Self.passing.contains(phase) { rest(after: expecting ? Self.answerTime : 2.5); if open || phase == .answer { follow() } }
    }
    /// The Mac's own voice, including the moment until the recogniser has caught up.
    private func echo(_ s: String) -> Bool { (speaking || Date().timeIntervalSince(voiceEnded) < 1.5) && Attention.isEcho(s, of: speaker.spoken) }

    var mood: Mood {
        switch phase {
        case .idle: timerRinging != nil ? .confirm : open ? .attentive : (mic == .on || mic == .starting || !Settings.current.wakeEnabled) ? .idle : .muted
        case .listening: .listening
        case .typing: .attentive
        case .thinking: .thinking
        case .confirm: .confirm
        case .answer: speaking ? .speaking : .attentive
        case .done: .done
        case .error: .error
        }
    }

    // MARK: Microphone

    func listenForWake() {
        guard Settings.current.wakeEnabled else { if mic != .off { listener.stop() }; return }
        Task { listener.start(hints: await hints()) }
    }
    /// Names that the recogniser should know: wake words, devices and rooms.
    private func hints() async -> [String] {
        var h = Settings.current.wakeWords
        for e in await engine.home.entities() where HomeAssistant.controllable.contains(e.domain) { h.append(e.name); if !e.area.isEmpty { h.append(e.area) } }
        var seen = Set<String>()
        return Array(h.filter { seen.insert($0).inserted }.prefix(100))
    }
    private func ready() {
        front = Task { await MacDesktop().front() }
        Task { [engine] in await engine.prime() }
    }

    // MARK: Entry points

    /// Click on the logo or the shortcut.
    func toggle() {
        if timerRinging != nil { silenceTimer(); return }
        switch phase {
        // Never a yes: the question may have appeared just as the shortcut was pressed to stop.
        case .thinking, .listening, .confirm: cancel()
        default: speaking ? cancel() : beginListening()
        }
    }
    func beginListening() {
        abandon(); hold(); ready()
        heard = ""; text = ""; sources = []; phase = .listening
        if mic == .on { listener.mode(.listening) } else {
            Task { listener.start(hints: await hints()); listener.mode(.listening) }
        }
    }
    func finishSpeaking() { if phase == .listening { listener.finishNow() } }
    func beginTyping() { abandon(); hold(); ready(); listener.mode(.busy); draft = ""; phase = .typing }
    func submitDraft() {
        let s = draft.trimmingCharacters(in: .whitespacesAndNewlines); draft = ""
        s.isEmpty ? settle() : submit(s, overheard: false)
    }
    /// Ends whatever is running, without touching what is shown.
    private func abandon() {
        run += 1; next = nil; running?.cancel(); running = nil; answerConsent(false); pointer.dismiss(); speaker.stop()
        Task { [engine] in await engine.assistant.dropGuess() }
    }
    func cancel() {
        Trace.event("cancelled", ["phase": .string("\(phase)"), "after_ms": .int(running == nil ? 0 : Int(Date().timeIntervalSince(startedAt) * 1000))])
        abandon(); board.hide()
        // A stop right after a command often means it was the wrong one.
        Task { [engine] in await engine.assistant.corrected() }
        // Whoever stops it wants quiet, not another twenty seconds of listening.
        settle(sleep: true)
    }
    /// "Hör auf zuzuhören".
    private func dismiss(_ d: TurnTaker.Dismissal) {
        Trace.event("dismissed", ["off": .bool(d == .off)])
        abandon(); board.hide(); hold(); open = false; chatter = 0
        if d == .off {
            Settings.update { $0.wakeEnabled = false }
            show(.done, L("Mikrofon aus. Klick auf mich, wenn du mich brauchst.", "Microphone off. Click me when you need me."), 4, sleep: true)
            listener.stop()
        } else { show(.done, L("Okay, ich höre weg.", "Okay, I stop listening."), 1.4, sleep: true); listener.mode(.asleep) }
    }
    func forget() { cancel(); last = ""; Task { [engine] in await engine.assistant.reset() } }

    // MARK: Voice

    private func act(_ a: TurnTaker.Act) {
        switch a { case .partial(let s), .anticipate(let s, _), .commit(let s, _): if echo(s) { return }; default: break }
        switch a {
        case .wake:
            ready()
            if phase == .idle || phase == .answer || phase == .done || phase == .error { speaker.stop(); hold(); heard = ""; text = ""; sources = []; phase = .listening; listener.mode(.listening, keep: true) }
        case .partial(let s):
            if phase == .thinking || speaking || timerRinging != nil, TurnTaker.isStop(s) { timerRinging != nil ? silenceTimer() : cancel(); return }
            if phase == .listening { heard = s }
        case .anticipate(let s, let named):
            guard phase == .listening || (phase != .thinking && phase != .confirm && phase != .typing), NumberCommand(s, visible: board.visible) == nil else { return }
            if named || phase == .listening { guess(s, overheard: false) }
            else {
                let context = last
                let strict = chatter > 1, asked = expecting
                let t = Task { asked ? true : await Self.meant(s, context, strict: strict) }
                gate = (s, t)
                Task { if await t.value, self.gate?.0 == s { self.guess(s, overheard: true) } }
            }
        case .commit(let s, let named): commit(s, named: named)
        case .dismiss: if phase == .listening { settle() }
        case .finalize: break
        }
    }
    /// Set by automated tests in place of the local model.
    @ObservationIgnored static var addressed: (@Sendable (String, String) -> Bool)?
    private static func meant(_ s: String, _ context: String, strict: Bool = false) async -> Bool { 
        if let addressed { return addressed(s, context) }
        if TurnTaker.isCorrection(s) { return await Attention.corrects(s, request: context) ?? Attention.looksLikeCommand(s) }
        return await Attention.addressed(s, context: context, strict: strict) ?? Attention.looksLikeCommand(s) }
    private func guess(_ s: String, overheard: Bool) {
        Task { [engine, front] in
            let app: FrontApp
            if let front { app = await front.value } else { app = await MacDesktop().front() }
            await engine.assistant.anticipate(s, app: app, overheard: overheard)
        }
    }
    private var waited: Int? { spokenAt.map { Int(Date().timeIntervalSince($0) * 1000) } }
    private func commit(_ s: String, named: Bool) {
        // Right after a restart of the microphone nothing has been measured yet.
        spokenAt = Date().timeIntervalSince(listener.lastVoice) < 60 ? listener.lastVoice : nil
        Trace.dialog("heard", ["text": .string(s), "named": .bool(named), "phase": .string("\(phase)"), "open": .bool(open)])
        var f: [String: JSON] = ["named": .bool(named), "words": .int(s.words.count), "phase": .string("\(phase)"), "open": .bool(open), "expecting": .bool(expecting)]
        if open { f["window_ms"] = .int(Int(Date().timeIntervalSince(openedAt) * 1000)) }
        Trace.event("heard", f)
        if timerRinging != nil { let idle = phase == .idle; silenceTimer(); if TurnTaker.isStop(s) || (idle && !named) { return } }
        if let d = TurnTaker.dismissal(s), named || open || speaking || phase == .thinking || phase == .confirm || phase == .listening { dismiss(d); return }
        if let t = TurnTaker.test(s, running: Trace.testing), named || open || phase == .listening || phase == .thinking { test(t); return }
        if !Settings.current.wakeEnabled, named, TurnTaker.wantsListening(s) {
            Settings.update { $0.wakeEnabled = true }; hold(); show(.done, L("Ich höre wieder zu.", "I am listening again."), 1.6, sleep: true); return
        }
        if named { chatter = 0 }
        if phase == .confirm {
            guard let yes = Attention.consent(s) else { return }
            // "Nein, an Paul" refuses and says what is wanted instead.
            if !yes, TurnTaker.isCorrection(s), !TurnTaker.isPlainRefusal(s) { submit(s, overheard: false) } else { answerConsent(yes) }
            return
        }
        if TurnTaker.isStop(s), phase == .thinking || phase == .answer || speaking { cancel(); return }
        if TurnTaker.isFarewell(s), named || open { speaker.stop(); Task { [engine] in await engine.assistant.dropGuess() }; settle(sleep: true); return }
        if phase != .typing, phase != .thinking, board.visible, NumberCommand(s, visible: true) != nil { submit(s, overheard: false); return }
        // A correction needs no name while a request is running, but it has to be meant for OpenSky.
        if !named, running != nil, phase == .thinking || phase == .answer, TurnTaker.isCorrection(s) {
            let id = run, context = heard
            Task { if await Self.meant(s, context), id == self.run, self.phase != .typing, self.phase != .confirm { Trace.event("steered"); self.submit(s, overheard: false) } }
            return
        }
        switch phase {
        case .thinking:
            // A new order replaces the running one. A follow-up without the name waits for its turn.
            if named { submit(s, overheard: false) } else {
                let id = run, context = heard
                Task { if await Self.meant(s, context) { if id == self.run, self.phase == .thinking { self.next = s } else if self.phase != .thinking, self.phase != .listening, self.phase != .typing, self.phase != .confirm { self.submit(s, overheard: true) } } }
            }
        case .typing: break
        case .listening: submit(s, overheard: false)
        default:
            if named { submit(s, overheard: false); return }
            guard open || speaking else { return }
            // An answer to a question needs no check. The planner can still stay silent.
            let context = last, strict = chatter > 1, asked = expecting, prepared = gate.flatMap { PlanCache.key($0.0) == PlanCache.key(s) ? $0.1 : nil } ?? Task { asked ? true : await Self.meant(s, context, strict: strict) }
            gate = nil
            Task {
                let mine = await prepared.value
                Trace.event("attention", ["mine": .bool(mine), "strict": .bool(strict), "asked": .bool(asked)])
                Trace.dialog("attention", ["text": .string(s), "mine": .bool(mine)])
                if !mine { self.ignored() } else if self.phase != .thinking, self.phase != .listening { self.submit(s, overheard: true) }
            }
        }
    }

    static let testTime = 3600.0
    /// Starts or ends a test, or marks what just happened as wrong.
    func test(_ t: TurnTaker.Test) {
        var say = L("Fehler gemerkt", "Mistake noted"), time = 1.4
        switch t {
        case .start:
            Settings.update { $0.testUntil = Date().timeIntervalSince1970 + Self.testTime }
            Trace.event("test", ["on": true])
            say = L("Testmodus läuft eine Stunde. Ich schreibe mit, was ich verstehe. Sag „Fehler“, wenn etwas nicht stimmt.", "Test mode runs for an hour. I write down what I understand. Say “mistake” when something is wrong."); time = 6
        case .stop:
            Trace.event("test", ["on": false]); Settings.update { $0.testUntil = 0 }
            say = L("Testmodus beendet", "Test mode ended")
        case .wrong(let what):
            Trace.event("marked", ["phase": .string("\(phase)")]); Trace.dialog("marked", ["note": .string(what), "to": .string(last)])
            // A wrong command must not be remembered as a shortcut.
            Task { [engine] in await engine.assistant.corrected() }
        }
        Task { [engine] in await engine.assistant.dropGuess() }
        // Work that is still running goes on.
        guard running == nil, phase != .confirm, phase != .typing else { return }
        speaker.stop(); hold(); heard = ""; sources = []; show(.done, say, time); follow()
    }

    /// Talk between people never prolongs the conversation, and three such sentences end it.
    private func ignored() {
        chatter += 1
        Trace.event("not_addressed", ["row": .int(chatter)])
        if chatter >= 3, open, !expecting { openTimer?.cancel(); self.sleep() }
    }

    // MARK: Running a request

    func submit(_ s: String, overheard: Bool) {
        run += 1; let id = run; next = nil; startedAt = Date(); Trace.nextRun()
        running?.cancel(); answerConsent(false); speaker.begin(); hold()
        heard = s; text = ""; sources = []; phase = .thinking
        listener.mode(.busy); firstText = nil
        let fixed = hooks(id), front = self.front
        self.front = nil
        if let c = NumberCommand(s, visible: board.visible) { number(c, id, fixed); return }
        board.hide()
        running = Task { [engine] in
            let app: FrontApp
            if let front { app = await front.value } else { app = await MacDesktop().front() }
            let r = await engine.assistant.run(s, app: app, overheard: overheard, hooks: fixed)
            self.finish(id, r, overheard: overheard)
        }
    }
    private func hooks(_ id: Int) -> Hooks {
        var hooks = Hooks()
        hooks.onText = { t in Task { @MainActor in self.stream(id, t) } }
        hooks.confirm = { q in await self.ask(id, q) }
        hooks.point = { p, l, c in await self.pointer.fly(to: p, label: l, click: c) }
        hooks.handsOn = { Self.hands() }
        return hooks
    }
    /// Numbers on the controls of the front window. No model is involved.
    private func number(_ c: NumberCommand, _ id: Int, _ hooks: Hooks) {
        let node: UINode? = if case .pick(let n) = c { board[n] } else { nil }
        if case .pick = c, node == nil { finish(id, Reply(.answer, L("Diese Nummer sehe ich nicht.", "I do not see that number.")), overheard: false); return }
        board.hide()
        running = Task { [engine] in
            var r = Reply(.done, L("Ausgeblendet", "Hidden"))
            do {
                if let node { r = try await engine.screen.pick(node, ToolContext(confirm: hooks.confirm, point: hooks.point, handsOn: hooks.handsOn)) }
                else if c == .show {
                    let list = try await engine.screen.numbered()
                    guard id == self.run, !Task.isCancelled else { return }
                    self.board.show(list)
                    r = list.isEmpty ? Reply(.answer, L("Hier finde ich nichts zum Anklicken.", "I find nothing to click here.")) : Reply(.done, L("Sag eine Nummer", "Say a number"))
                }
            } catch is CancellationError { r = Reply(.silent) } catch { r = Reply(.failed, (error as? SkyError)?.text ?? L("Das hat nicht geklappt.", "That did not work.")) }
            self.finish(id, r, overheard: r.kind == .silent)
        }
    }
    /// Counts real clicks and key presses, so OpenSky stops when the person takes over.
    nonisolated static func hands() -> Int {
        [CGEventType.leftMouseDown, .rightMouseDown, .keyDown].reduce(0) { $0 + Int(CGEventSource.counterForEventType(.hidSystemState, eventType: $1)) }
    }
    private func stream(_ id: Int, _ t: String) {
        guard id == run, phase == .thinking || phase == .answer else { return }
        if firstText == nil { firstText = waited }
        text = t; phase = .answer
        if Settings.current.speakReplies { speaker.grow(t, final: false) }
    }
    private func finish(_ id: Int, _ r: Reply, overheard: Bool) {
        guard id == run else { return }
        running = nil; onReply(r)
        var f: [String: JSON] = ["kind": .string(r.kind.rawValue), "model_ms": .int(r.ms), "calls": .int(r.modelCalls), "cached_plan": .bool(r.fromCache), "speculative": .bool(r.speculative)]
        if let w = waited { f["since_speech_ms"] = .int(w) }
        if let t = firstText { f["first_text_ms"] = .int(t) }
        Trace.event("turn", f); spokenAt = nil
        Trace.dialog("reply", ["to": .string(heard), "kind": .string(r.kind.rawValue), "text": .string(r.text)])
        last = "\(heard) → \(r.text)"
        sources = r.sources
        if r.stopped { next = nil }
        if let s = next, r.kind != .question, r.kind != .ended { next = nil; open = true; submit(s, overheard: true); return }
        switch r.kind {
        case .silent where overheard:
            hold(); phase = .idle; heard = ""; text = ""
            ignored()
            let left = openUntil.timeIntervalSinceNow
            if open, left > 0.5 { listener.mode(.open); close(after: left) } else { self.sleep() }
        case .silent:
            // Someone who says the name always gets a reaction.
            let t = L("Das habe ich nicht verstanden. Noch einmal?", "I did not catch that. Once more?")
            expecting = true; show(.answer, t, Self.answerTime); speak(t); if !speaking { follow() }
        case .ended: chatter = 0; open = false; r.text.isEmpty ? settle(sleep: true) : show(.done, r.text, 1.2, sleep: true)
        case .failed: fail(r.text)
        case .done: show(.done, r.text, min(3.2, 1.3 + Double(r.text.count) * 0.02)); follow()
        case .question:
            expecting = true; show(.answer, r.text, Self.answerTime); speak(r.text); if !speaking { follow() }
        case .answer: show(.answer, r.text, min(24, 4 + Double(r.text.count) * 0.055)); speak(r.text); if !speaking { follow() }
        }
    }
    private func speak(_ t: String) { if Settings.current.speakReplies { speaker.grow(t, final: true) } }
    private func show(_ p: Phase, _ t: String, _ seconds: Double, sleep: Bool = false) { text = t; phase = p; if !speaking { rest(after: seconds, sleep: sleep) } }
    private func fail(_ t: String) { pointer.dismiss(); show(.error, t, 5); follow() }

    // MARK: Confirmation

    private func ask(_ id: Int, _ q: String) async -> Bool {
        guard id == run else { return false }
        let shown = Date()
        hold(); text = q; phase = .confirm
        listener.mode(.open, fresh: true)
        if Settings.current.speakReplies { speaker.begin(); speaker.grow(q, final: true) }
        let yes = await withCheckedContinuation { c in
            consent = c
            let w = DispatchWorkItem { [weak self] in self?.answerConsent(false) }
            restTimer = w; DispatchQueue.main.asyncAfter(deadline: .now() + 40, execute: w)
        }
        Trace.event("confirm", ["yes": .bool(yes), "ms": .int(Int(Date().timeIntervalSince(shown) * 1000)), "replaced": .bool(id != run)])
        if id == run { hold(); text = ""; phase = .thinking; listener.mode(.busy) }
        return yes
    }
    func answerConsent(_ yes: Bool) { let c = consent; consent = nil; c?.resume(returning: yes) }

    // MARK: Coming to rest

    private func hold() { expecting = false; restTimer?.cancel(); restTimer = nil; openTimer?.cancel(); openTimer = nil; gate = nil }
    private func rest(after s: Double, sleep: Bool = false) {
        restTimer?.cancel()
        let w = DispatchWorkItem { [weak self] in guard let self, !self.hovering, !self.speaking else { return }; self.phase = .idle; if sleep { self.sleep() } }
        restTimer = w; DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: w)
    }
    /// Keeps listening for a follow-up for a while.
    private func follow() {
        open = true; openedAt = Date(); listener.mode(.open); openTimer?.cancel()
        let time = max(board.visible ? NumberBoard.time : 0, expecting ? Self.answerTime : Settings.current.continuous ? 90 : Self.followTime)
        openUntil = Date().addingTimeInterval(time); close(after: time)
    }
    static var followTime = 20.0
    private func close(after s: Double, again: Int = 0) {
        openTimer?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // Never in the middle of a sentence. A running television does not keep it open for ever.
            again < 8 && Date().timeIntervalSince(self.listener.lastVoice) < 1.6 ? self.close(after: 1, again: again + 1) : self.sleep()
        }
        openTimer = w; DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: w)
    }
    private func settle(sleep: Bool = false) { hold(); phase = .idle; heard = ""; text = ""; if sleep || !open { self.sleep() } else { follow() } }
    private func sleep() { if open { Trace.event("window_closed", ["after_ms": .int(Int(Date().timeIntervalSince(openedAt) * 1000)), "chatter": .int(chatter)]) }; open = false; expecting = false; if phase == .listening || phase == .thinking || phase == .confirm { return }; Settings.current.wakeEnabled ? listener.mode(.asleep) : listener.stop() }

    // MARK: Timers

    private func ring(_ t: SkyTimer) {
        timerRinging = t
        // It never covers a question, a running request or something being typed.
        if phase == .idle || Self.passing.contains(phase) { speaker.stop(); hold(); phase = .idle; listener.mode(.open); open = true }
        bell = NSSound(named: "Glass"); bell?.loops = true; bell?.play()
        DispatchQueue.main.asyncAfter(deadline: .now() + 45) { [weak self] in if self?.timerRinging == t { self?.silenceTimer() } }
    }
    func silenceTimer() { bell?.stop(); bell = nil; timerRinging = nil; if phase == .idle { settle(sleep: true) } }
    var timerText: String { timerRinging.map { $0.label.isEmpty ? L("Timer abgelaufen", "Timer finished") : $0.label } ?? "" }

    /// Puts the interface into a given state for screenshots.
    func pose(_ p: Phase, heard: String = "", text: String = "", sources: [Source] = [], open: Bool = false, speaking: Bool = false) {
        hold(); self.heard = heard; self.text = text; self.sources = sources; self.open = open; self.speaking = speaking; mic = .on; phase = p
    }
}
