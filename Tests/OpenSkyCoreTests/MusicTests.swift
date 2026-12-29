// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Testing
@testable import OpenSkyCore

/// The player works, but its Google sign-in has expired.
struct MusicTests {
    private func music(broken: Set<String>) async throws -> (MusicTool, FakeMCP, Connections) {
        let f = FakeMCP([["name": "status", "inputSchema": ["type": "object"]]]), playing = Playing()
        f.answer = { name, _ in
            if broken.contains(name) { return ["content": [["type": "text", "text": "Google-Anfrage fehlgeschlagen. Kanal, Freigabe und IDs prüfen."]], "isError": true] }
            if name.hasPrefix("play_") || name == "resume_last" { playing.on = true }
            return ["content": [["type": "text", "text": .string(playing.on ? #"{"playing":true,"current":"b","title":"Get Lucky"}"# : #"{"playing":false}"#)]]]
        }
        let c = Connections(cache: nil) { MCPClient($0) { _ in f } }
        await c.configure([ServerConfig(id: "m", command: "x", role: "music")])
        return (MusicTool(c), f, c)
    }
    private final class Playing: @unchecked Sendable { var on = false }
    private func names(_ f: FakeMCP) -> [String] { f.calls.compactMap { $0["name"].string }.filter { $0 != "status" } }

    @Test func plainMusicPlaysWithoutTheAccount() async throws {
        let (m, f, c) = try await music(broken: ["play_mix"])
        let r = try await m.run(["action": "play", "kind": "mix"], ToolContext())
        #expect(names(f) == ["play_mix", "resume_last"]); #expect(r.final && r.summary.contains("Get Lucky") && r.summary.contains("Google"))
        await c.shutdown()
    }
    @Test func fallsBackToTheHistory() async throws {
        let (m, f, c) = try await music(broken: ["play_mix", "resume_last"])
        _ = try await m.run(["action": "play", "kind": "mix"], ToolContext()); #expect(names(f) == ["play_mix", "resume_last", "play_history"])
        await c.shutdown()
    }
    @Test func playlistsSayWhatToDo() async throws {
        let (m, _, c) = try await music(broken: ["list_playlists"])
        do { _ = try await m.run(["action": "play", "kind": "playlist", "query": "Sommer"], ToolContext()); Issue.record("no error") }
        catch let e as SkyError { #expect(e.kind == .auth && e.text.contains("Google verbinden")) }
        await c.shutdown()
    }
    @Test func aWorkingAccountIsUntouched() async throws {
        let (m, f, c) = try await music(broken: [])
        let r = try await m.run(["action": "play", "kind": "mix"], ToolContext()); #expect(names(f) == ["play_mix"] && r.summary == "Get Lucky")
        await c.shutdown()
    }
}

extension MusicTests {
    @Test func verifiedPearNeedsOneRoundTrip() async throws {
        let (m, f, c) = try await music(broken: [])
        f.answer = { _, _ in
            ["content": [["type":"text", "text": .string(#"{"backend":"pear","paused":false,"id":"b","track":{"title":"B"},"playback_check":"progress"}"#)]]]
        }
        let r = try await m.run(["action":"play", "kind":"song", "query":"B"], ToolContext())
        #expect(r.summary == "B" && r.final)
        #expect(f.calls.map { $0["name"].string } == ["play_search"])
        await c.shutdown()
    }
    @Test func noStaleReceipt() {
        let proof: JSON = ["backend":"pear","id":"a","paused":false,"playback_check":"audio"]
        #expect(MusicTool.verified(proof))
        for (k,v) in (["stale":true, "playing":false, "current":"b", "paused":true, "id":"", "backend":"native", "playback_check":"pending"] as [String:JSON]) {
            var fields = proof.object!
            fields[k] = v
            #expect(!MusicTool.verified(.object(fields)))
        }
    }
    @Test func pendingNativeMustMatchRequestedTrack() async throws {
        let (m, f, c) = try await music(broken: [])
        let first = Playing()
        f.answer = { op, _ in
            let body: String
            if op != "status" { body = #"{"backend":"native","id":"b"}"# }
            else if !first.on { first.on = true; body = #"{"playing":true,"current":"a","title":"Old"}"# }
            else { body = #"{"playing":true,"current":"b","title":"New"}"# }
            return ["content":[["type":"text","text":.string(body)]]]
        }
        let r = try await m.run(["action":"play","query":"New"], ToolContext())
        #expect(r.summary == "New")
        #expect(f.calls.count == 3)
        await c.shutdown()
    }
}
