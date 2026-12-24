// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Network
import Security

/// Home Assistant's own OAuth flow. The person signs in on their Home Assistant page in the browser.
/// OpenSky only receives a revocable token and stores it in the keychain.
public actor HomeAuth {
    public static let shared = HomeAuth()
    struct Grant: Codable { var origin: String; var client: String?; var refresh: String?; var longLived: String? }
    private var access: (origin: String, token: String, expires: Date)?
    private var refreshing: Task<String, Error>?

    private func grant() -> Grant? { Secrets.read(Secrets.homeAssistant).flatMap { try? JSONDecoder().decode(Grant.self, from: Data($0.utf8)) } }
    private func save(_ g: Grant) throws { try Secrets.write(String(decoding: JSONEncoder().encode(g), as: UTF8.self), Secrets.homeAssistant) }

    public func accessToken(for base: URL) async throws -> String {
        let origin = base.absoluteString
        if let access, access.origin == origin, access.expires > Date().addingTimeInterval(60) { return access.token }
        guard let g = grant(), g.origin == origin else { throw SkyError(L("Nicht angemeldet.", "Not signed in."), .auth) }
        if let t = g.longLived { return t }
        if let refreshing { return try await refreshing.value }
        guard let r = g.refresh, let client = g.client else { throw SkyError(L("Nicht angemeldet.", "Not signed in."), .auth) }
        let t = Task { try await self.exchange(base, ["grant_type": "refresh_token", "refresh_token": r, "client_id": client]) }
        refreshing = t
        defer { refreshing = nil }
        return try await t.value
    }
    /// For people who prefer a long-lived token from their Home Assistant profile.
    public func use(token: String, for base: URL) throws { try save(Grant(origin: base.absoluteString, longLived: token)); access = nil }

    public func signOut() async {
        if let g = grant(), let r = g.refresh, let u = URL(string: g.origin) {
            var q = URLRequest(url: u.appendingPathComponent("auth/revoke"))
            q.httpMethod = "POST"
            q.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            q.httpBody = Self.form(["token": r])
            _ = try? await URLSession.shared.data(for: q)
        }
        Secrets.delete(Secrets.homeAssistant)
        access = nil
    }

    /// Opens the sign-in page and waits for the redirect to a loopback address.
    public func signIn(_ base: URL, open: @escaping @Sendable (URL) -> Void) async throws {
        let receiver = try LoopbackReceiver()
        let port = try await receiver.start()
        defer { receiver.stop() }
        let client = "http://127.0.0.1:\(port)/", redirect = client + "callback"
        var bytes = [UInt8](repeating: 0, count: 24)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw SkyError("random") }
        let nonce = Data(bytes).map { String(format: "%02x", $0) }.joined()
        var c = URLComponents(url: base.appendingPathComponent("auth/authorize"), resolvingAgainstBaseURL: false)!
        c.queryItems = [.init(name: "client_id", value: client), .init(name: "redirect_uri", value: redirect),
                        .init(name: "response_type", value: "code"), .init(name: "state", value: nonce)]
        open(c.url!)
        let answer = try await withTimeout(300, "Home Assistant") { try await receiver.wait() }
        guard answer["state"] == nonce, let code = answer["code"] else { throw SkyError(L("Die Anmeldung wurde nicht abgeschlossen.", "The sign-in was not completed."), .auth) }
        _ = try await exchange(base, ["grant_type": "authorization_code", "code": code, "client_id": client])
    }

    private func exchange(_ base: URL, _ fields: [String: String]) async throws -> String {
        var q = URLRequest(url: base.appendingPathComponent("auth/token"))
        q.httpMethod = "POST"
        q.timeoutInterval = 10
        q.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        q.httpBody = Self.form(fields)
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (d, r) = try await session.data(for: q)
        let status = (r as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, let j = try? JSON.parse(d), let token = j["access_token"].string else {
            throw SkyError(L("Home Assistant hat die Anmeldung abgelehnt.", "Home Assistant rejected the sign-in."), [400, 401, 403].contains(status) ? .auth : .offline)
        }
        if let r = j["refresh_token"].string { try save(Grant(origin: base.absoluteString, client: fields["client_id"], refresh: r)) }
        access = (base.absoluteString, token, Date().addingTimeInterval(j["expires_in"].double ?? 1800))
        return token
    }
    static func form(_ f: [String: String]) -> Data {
        var ok = CharacterSet.alphanumerics; ok.insert(charactersIn: "-._~")
        return Data(f.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: ok) ?? "")" }.joined(separator: "&").utf8)
    }
}

/// Accepts exactly one browser redirect on 127.0.0.1.
final class LoopbackReceiver: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "opensky.signin")
    private let stream: AsyncStream<[String: String]>
    private let feed: AsyncStream<[String: String]>.Continuation

    init() throws {
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: p)
        (stream, feed) = AsyncStream.makeStream()
    }
    func start() async throws -> UInt16 {
        listener.newConnectionHandler = { [queue, feed] c in
            c.start(queue: queue)
            c.receive(minimumIncompleteLength: 1, maximumLength: 8192) { d, _, _, _ in
                let line = String(decoding: d ?? Data(), as: UTF8.self).split(separator: "\r\n").first ?? ""
                let parts = line.split(separator: " ")
                var fields: [String: String] = [:]
                let hit = parts.count > 1 && parts[0] == "GET" && parts[1].hasPrefix("/callback?")
                if hit, let u = URLComponents(string: String(parts[1])) { for i in u.queryItems ?? [] { fields[i.name] = i.value } }
                let body = hit ? "<!doctype html><meta charset=utf-8><title>OpenSky</title><body style='font:17px -apple-system;display:grid;place-items:center;height:90vh;color-scheme:light dark'>"
                    + L("OpenSky ist verbunden. Du kannst diesen Tab schließen.", "OpenSky is connected. You can close this tab.") : ""
                let head = "HTTP/1.1 \(hit ? "200 OK" : "404 Not Found")\r\nContent-Type: text/html; charset=utf-8\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
                c.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in c.cancel() })
                if hit { feed.yield(fields); feed.finish() }
            }
        }
        return try await withCheckedThrowingContinuation { (k: CheckedContinuation<UInt16, Error>) in
            nonisolated(unsafe) var open = true
            listener.stateUpdateHandler = { [listener] s in
                guard open else { return }
                switch s {
                case .ready: open = false; k.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let e): open = false; k.resume(throwing: e)
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }
    func wait() async throws -> [String: String] {
        for await f in stream { return f }
        throw CancellationError()
    }
    func stop() { listener.cancel(); feed.finish() }
}
