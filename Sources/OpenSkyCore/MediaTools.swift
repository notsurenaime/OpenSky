// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Music through a NotchMusic MCP server.
public struct MusicTool: Tool {
    let c: Connections
    public init(_ c: Connections) { self.c = c }
    public let name = "music"
    public let summary = "NotchMusic: songs, artists, albums, own playlists, mixes, moods, radio stations. play needs query and kind. Volume here is the player only. All spoken wishes for music use this unless another app is named."
    public var parameters: JSON {
        Schema.object([
            "action": Schema.choice(["play", "pause", "resume", "stop", "next", "previous", "restart", "volume", "volume_change", "mute", "unmute", "seek", "shuffle", "repeat", "like", "sleep_timer", "status", "lyrics", "search"]),
            "kind": Schema.choice(["song", "artist", "album", "playlist", "mood", "station", "mix", "similar", "last"], "for play. mix = personal mix, similar = radio based on the current song, last = previous queue"),
            "query": Schema.text("title, artist, mood, station …"),
            "value": Schema.number("percent, signed points, signed seconds or minutes"),
            "on": ["type": "boolean", "description": "shuffle, repeat"], "more": moreField,
        ], ["action"])
    }
    public func available() async -> Bool { await c.hasRole("music") }
    public func repeatable(_ a: JSON) -> Bool { !["status", "lyrics", "search", "like"].contains(a["action"].string ?? "") && a["more"].bool != true }

    func call(_ tool: String, _ args: JSON = [:], timeout: Double = 25, read: Bool = false) async throws -> JSON {
        let r = try await c.call(role: "music", tool, args, timeout: timeout, read: read)
        if r.isError {
            // The player answers "Google-Anfrage fehlgeschlagen" when its sign-in has expired. That says nothing about what to do.
            if r.text.localizedCaseInsensitiveContains("google") { Trace.event("music_account"); throw SkyError(Self.signIn, .auth) }
            throw SkyError(r.text.clipped(220))
        }
        return r.json
    }
    static var signIn: String { L("NotchMusic kommt nicht an dein Google-Konto. Melde dich in „Google verbinden“ neu an.", "NotchMusic cannot reach your Google account. Sign in again with “Google verbinden”.") }
    public func run(_ a: JSON, _ x: ToolContext) async throws -> ToolOutput {
        let q = a["query"].string, v = a["value"].int
        func need(_ s: String?) throws -> JSON {
            guard let s, !s.isEmpty else { throw SkyError("query is required", .invalid) }
            return .string(s.clipped(400))
        }
        func number(_ r: ClosedRange<Int>) throws -> JSON {
            guard let v, r.contains(v) else { throw SkyError("value \(r.lowerBound)…\(r.upperBound) is required", .invalid) }
            return .int(v)
        }
        switch a["action"].string {
        case "play": return try await play(a["kind"].string ?? "song", q)
        case "pause": _ = try await call("pause"); return .done(L("Musik pausiert", "Music paused"))
        case "resume": _ = try await call("resume"); return try await started()
        case "stop": _ = try await call("stop"); return .done(L("Musik gestoppt", "Music stopped"))
        case "next": _ = try await call("next"); return try await started()
        case "previous": _ = try await call("previous"); return try await started()
        case "restart": _ = try await call("restart"); return .done(L("Von vorn", "From the start"))
        case "volume": _ = try await call("set_volume", ["percent": try number(0...100)]); return .done(L("Musik \(v!) %", "Music \(v!)%"))
        case "volume_change": _ = try await call("adjust_volume", ["delta": try number(-100...100)]); return .done(v! > 0 ? L("Musik lauter", "Music louder") : L("Musik leiser", "Music quieter"))
        case "mute", "unmute":
            let on = a["action"].string == "mute"
            _ = try await call("mute", ["enabled": .bool(on)])
            return .done(on ? L("Musik stumm", "Music muted") : L("Musik an", "Music unmuted"))
        case "seek": _ = try await call("seek", ["seconds": try number(-86400...86400), "relative": true]); return .done("\(v! > 0 ? "+" : "")\(v!) s")
        case "shuffle": let on = a["on"].bool ?? true; _ = try await call("shuffle", ["enabled": .bool(on)]); return .done(on ? L("Zufall an", "Shuffle on") : L("Zufall aus", "Shuffle off"))
        case "repeat": let on = a["on"].bool ?? true; _ = try await call("repeat_mode", ["mode": on ? "one" : "off"]); return .done(on ? L("Wiederholen an", "Repeat on") : L("Wiederholen aus", "Repeat off"))
        case "like": _ = try await call("toggle_like"); return .done(L("Bewertung geändert", "Rating changed"))
        case "sleep_timer": _ = try await call("sleep_timer", ["minutes": try number(0...1440)]); return .done(v == 0 ? L("Sleeptimer aus", "Sleep timer off") : L("Sleeptimer \(v!) min", "Sleep timer \(v!) min"))
        case "status": return ToolOutput(Self.describe(try await call("status", read: true)))
        case "lyrics": return ToolOutput(try await call("lyrics", read: true).text.clipped(3000))
        case "search": return ToolOutput(try await call("search", ["query": try need(q), "limit": 6], read: true).text.clipped(2500))
        default: throw SkyError("Unknown action", .invalid)
        }
    }

    private func play(_ kind: String, _ q: String?) async throws -> ToolOutput {
        func need() throws -> JSON { guard let q, !q.isEmpty else { throw SkyError("query is required", .invalid) }; return .string(q.clipped(400)) }
        let before = try? await call("status", read: true)
        var hint = ""
        let clock = Stopwatch()
        switch kind {
        case "song": _ = try await call("play_search", ["query": try need()], timeout: 40)
        case "mood": _ = try await call("play_mood", ["mood": try need()], timeout: 40)
        case "station": _ = try await call("play_station", ["query": try need()], timeout: 40)
        case "mix":
            do { _ = try await call("play_mix", timeout: 40) }
            catch let e as SkyError where [.auth, .message].contains(e.kind) {
                // "Mach Musik an" should play something. What was heard on this Mac needs no account.
                do { _ = try await call("resume_last", timeout: 40) }
                catch let f as SkyError where [.auth, .message].contains(f.kind) {
                    do { _ = try await call("play_history", timeout: 40) } catch is SkyError { throw e }
                }
                if e.kind == .auth { hint = L("Google-Anmeldung abgelaufen, das ist zuletzt Gehörtes", "Google sign-in expired, this is what you heard last") }
            }
        case "similar": _ = try await call("start_radio", timeout: 40)
        case "last": _ = try await call("resume_last", timeout: 40)
        case "artist", "album":
            let r = try await call("search", ["query": try need(), "category": .string(kind + "s"), "limit": 3], timeout: 30, read: true)
            // Fall back to a plain song search if the catalogue has no such page.
            guard let id = Self.firstID(r, ["browse_id", "browseId", "id", "playlist_id"]) else { _ = try await call("play_search", ["query": try need()], timeout: 40); break }
            _ = try await call("play_" + kind, ["id": .string(id)], timeout: 40)
        case "playlist":
            let r = try await call("list_playlists", ["limit": 50], timeout: 30, read: true)
            let rows = Self.rows(r)
            let k = try need().string!.folded
            let hits = rows.filter { ($0["title"].string ?? $0["name"].string ?? "").folded == k }
            let near = hits.isEmpty ? rows.filter { let t = ($0["title"].string ?? $0["name"].string ?? "").folded; return !t.isEmpty && (t.contains(k) || k.contains(t)) } : hits
            guard near.count == 1, let id = near[0]["playlist_id"].string ?? near[0]["id"].string else {
                let names = (near.isEmpty ? rows : near).prefix(8).compactMap { $0["title"].string ?? $0["name"].string }
                throw SkyError(L("Welche Playlist? ", "Which playlist? ") + names.joined(separator: ", "), .ambiguous)
            }
            _ = try await call("play_playlist", ["playlist_id": .string(id)], timeout: 40)
        default: throw SkyError("Unknown kind", .invalid)
        }
        let asked = clock.ms
        // Where the time goes, and whether the same title came again.
        func note(_ ok: Bool, _ same: Bool) { Trace.event("music_start", ["kind": .string(kind), "service_ms": .int(asked), "player_ms": .int(clock.ms - asked), "ok": .bool(ok), "same_title": .bool(same)]) }
        var out: ToolOutput
        do { out = try await started(changedFrom: kind == "similar" ? nil : before?["current"].string) } catch { note(false, false); throw error }
        note(true, before.map(Self.track) == out.summary)
        if !hint.isEmpty { out.summary += " · " + hint; out.text += " (" + hint + ")" }
        return out
    }
    static func rows(_ r: JSON) -> [JSON] { r.array ?? r.object?.values.compactMap(\.array).max { $0.count < $1.count } ?? [] }
    static func firstID(_ r: JSON, _ keys: [String]) -> String? {
        for row in rows(r) { for k in keys { if let s = row[k].string, !s.isEmpty { return s } } }
        return nil
    }
    static func track(_ s: JSON) -> String {
        let t = s["track"]
        let title = t.string ?? t["title"].string ?? s["title"].string ?? "", artist = t["artist"].string ?? (t["artists"].array ?? []).compactMap { $0.string ?? $0["name"].string }.joined(separator: ", ")
        return [title, artist].filter { !$0.isEmpty }.joined(separator: " – ")
    }
    static func describe(_ s: JSON) -> String {
        let playing = s["playing"].bool == true && s["paused"].bool != true
        let t = track(s)
        return "\(playing ? "playing" : s["paused"].bool == true && !t.isEmpty ? "paused" : "stopped")\(t.isEmpty ? "" : ": " + t), volume \(s["volume"].int ?? 0)%, position \(s["elapsed"].int ?? 0)/\(s["duration"].int ?? 0) s"
    }
    /// Starting a stream takes a moment. Success is reported once the player confirms it.
    private func started(changedFrom old: String? = nil) async throws -> ToolOutput {
        var last: JSON = .null
        for i in 0..<36 {
            if i > 0 { try await Task.sleep(for: .milliseconds(i < 10 ? 60 : 160)) }
            last = try await call("status", read: true)
            let playing = last["playing"].bool == true && last["paused"].bool != true && last["stale"].bool != true
            if playing, i > 8 || old == nil || last["current"].string != old { let t = Self.track(last); return .done(t.isEmpty ? L("Musik läuft", "Music is playing") : t) }
        }
        throw SkyError(L("Der Player hat den Start nicht bestätigt.", "The player did not confirm playback.") + " " + (last["note"].string ?? "").clipped(120))
    }
}

/// Floating video and live TV through a Popover (Popout) MCP server.
public struct VideoTool: Tool {
    let c: Connections
    public init(_ c: Connections) { self.c = c }
    public let name = "video"
    public let summary = "Popover: floating video window and live TV. play = YouTube search, URL or series; tv = live channel. If the request refers to something visible in the current browser, use the screen instead."
    public var parameters: JSON {
        Schema.object([
            "action": Schema.choice(["play", "tv", "pause", "resume", "stop", "next", "previous", "volume", "volume_change", "seek", "fullscreen", "pin", "place", "whats_on", "status", "search"]),
            "query": Schema.text("title, channel or URL"), "value": Schema.number("percent, signed points, signed seconds, or width for place"),
            "position": Schema.choice(["center", "top-left", "top", "top-right", "left", "right", "bottom-left", "bottom", "bottom-right"]),
            "monitor": Schema.number(), "on": ["type": "boolean", "description": "fullscreen, pin"], "more": moreField,
        ], ["action"])
    }
    public func available() async -> Bool { await c.hasRole("video") }
    public func repeatable(_ a: JSON) -> Bool { !["status", "whats_on", "search"].contains(a["action"].string ?? "") && a["more"].bool != true }
    func call(_ action: String, _ args: [String: JSON] = [:], timeout: Double = 40, read: Bool = false) async throws -> JSON {
        let r = try await c.call(role: "video", "popout", .object(args.merging(["action": .string(action)]) { $1 }), timeout: timeout, read: read)
        if r.isError { throw SkyError(r.text.clipped(220)) }
        return r.json
    }
    public func run(_ a: JSON, _ x: ToolContext) async throws -> ToolOutput {
        let q = a["query"].string, v = a["value"].int
        func need() throws -> JSON { guard let q, !q.isEmpty else { throw SkyError("query is required", .invalid) }; return .string(q.clipped(2000)) }
        func number(_ r: ClosedRange<Int>) throws -> JSON { guard let v, r.contains(v) else { throw SkyError("value is required", .invalid) }; return .int(v) }
        switch a["action"].string {
        case "play": return try await started(call("play", ["query": try need()]))
        case "tv": return try await started(call("tv_play", ["station": try need()]))
        case "next": return try await started(call("next"))
        case "previous": return try await started(call("previous"))
        case "pause": _ = try await call("pause"); return .done(L("Video pausiert", "Video paused"))
        case "resume": _ = try await call("resume"); return .done(L("Video läuft", "Video playing"))
        case "stop": _ = try await call("stop"); return .done(L("Video beendet", "Video closed"))
        case "volume": _ = try await call("volume", ["value": try number(0...100)]); return .done("Video \(v!) %")
        case "volume_change": _ = try await call("volume_step", ["value": try number(-100...100)]); return .done(v! > 0 ? L("Video lauter", "Video louder") : L("Video leiser", "Video quieter"))
        case "seek": _ = try await call("seek", ["value": try number(-86400...86400)]); return .done("\(v! > 0 ? "+" : "")\(v!) s")
        case "fullscreen", "pin":
            let on = a["on"].bool ?? true, what = a["action"].string!
            _ = try await call(what, ["query": on ? "on" : "off"])
            return .done(what == "pin" ? (on ? L("Angeheftet", "Pinned") : L("Gelöst", "Unpinned")) : (on ? L("Vollbild", "Full screen") : L("Fenster", "Windowed")))
        case "place":
            var p: [String: JSON] = [:]
            if let s = a["position"].string { p["anchor"] = .string(s) }
            if let v { p["width"] = .int(max(320, min(v, 8192))) }
            if let m = a["monitor"].int { p["monitor"] = .int(m) }
            guard !p.isEmpty else { throw SkyError("position, value or monitor is required", .invalid) }
            _ = try await call("window", p)
            return .done(L("Video verschoben", "Video moved"))
        case "whats_on": return ToolOutput(try await call("tv_now", q.map { ["station": .string($0)] } ?? [:], read: true).text.clipped(3000))
        case "search": return ToolOutput(try await call("search", ["query": try need(), "limit": 6], read: true).text.clipped(3000))
        case "status": return ToolOutput(Self.describe(try await call("status", read: true)))
        default: throw SkyError("Unknown action", .invalid)
        }
    }
    static func describe(_ s: JSON) -> String {
        "\(s["state"].string ?? "idle")\(s["title"].string.map { ": " + $0 } ?? s["station"].string.map { ": " + $0 } ?? ""), volume \(s["volume"].int ?? 0)%, position \(s["seconds"].int ?? 0) s"
    }
    private func started(_ first: JSON) async throws -> ToolOutput {
        var s = first
        for i in 0..<14 {
            let state = s["state"].string ?? ""
            if state == "playing" { return .done(s["title"].string ?? s["station"].string ?? L("Video läuft", "Video playing")) }
            if state == "failed" { throw SkyError((s["error"].string ?? L("Das Video ließ sich nicht starten.", "The video did not start.")).clipped(160)) }
            try await Task.sleep(for: .milliseconds(i < 5 ? 120 : 400))
            s = try await call("status", read: true)
        }
        if ["loading", "buffering"].contains(s["state"].string ?? "") { return ToolOutput("still loading", summary: L("Video lädt noch", "Video is still loading"), final: true) }
        throw SkyError(L("Das Video ließ sich nicht starten.", "The video did not start."))
    }
}
