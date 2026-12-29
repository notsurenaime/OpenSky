// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Synchronization

/// Web search through a SearXNG instance the person runs or trusts.
public final class WebSearch: Tool {
    public let name = "web_search"
    public let summary = "Current facts, news, weather, prices, opening hours. Put only public search words into query, never private data from this conversation. Issue several searches at once if a question has independent parts."
    public var parameters: JSON { Schema.object(["query": ["type": "string", "maxLength": 300], "fresh": Schema.choice(["day", "week", "month", "year"], "limit to recent results")], ["query"]) }
    struct Hit: Sendable { var title, url, host, text: String }
    private let cache = Mutex<[String: (Date, [Hit])]>([:])
    /// Pages may only be opened if a search returned them.
    let known = Mutex<[String]>([])
    private let session: URLSession
    private let endpoint: @Sendable () -> String

    public init(endpoint: @escaping @Sendable () -> String = { Settings.current.searchURL }) {
        self.endpoint = endpoint
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 9
        c.urlCache = nil
        session = URLSession(configuration: c, delegate: NoRedirect(), delegateQueue: nil)
    }
    public func available() async -> Bool { !endpoint().isEmpty }
    /// Keeps the connection to the search server open. Sends no query.
    public func warm() async {
        guard let u = URL(string: endpoint()), !endpoint().isEmpty else { return }
        var r = URLRequest(url: u.appendingPathComponent("healthz")); r.timeoutInterval = 4
        _ = try? await session.data(for: r)
    }

    public func run(_ a: JSON, _ x: ToolContext) async throws -> ToolOutput {
        let q = (a["query"].string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { throw SkyError("query is required", .invalid) }
        let hits = try await search(q, a["fresh"].string)
        if hits.isEmpty { return ToolOutput("No results. Say so or try different words.") }
        known.withLock { k in k.append(contentsOf: hits.map(\.url)); if k.count > 200 { k.removeFirst(k.count - 200) } }
        return ToolOutput(hits.enumerated().map { "[\($0 + 1)] \($1.title) — \($1.host)\n\($1.text)\n\($1.url)" }.joined(separator: "\n"),
                          sources: hits.map { Source(title: $0.title, url: $0.url) })
    }
    func search(_ q: String, _ fresh: String?) async throws -> [Hit] {
        let key = q.lowercased() + "|" + (fresh ?? "")
        if let (t, h) = cache.withLock({ $0[key] }), Date().timeIntervalSince(t) < 600 { return h }
        guard var c = URLComponents(string: endpoint()) else { throw SkyError(L("Die Suchadresse ist ungültig.", "The search address is invalid."), .invalid) }
        if !c.path.hasSuffix("/search") { c.path = (c.path.hasSuffix("/") ? String(c.path.dropLast()) : c.path) + "/search" }
        c.queryItems = [.init(name: "q", value: q), .init(name: "format", value: "json"), .init(name: "language", value: Settings.language == .german ? "de-DE" : "en-US")]
        if let fresh { c.queryItems?.append(.init(name: "time_range", value: fresh)) }
        let d: Data, r: URLResponse
        do { (d, r) = try await session.data(from: c.url!) } catch let e as URLError where e.code != .cancelled {
            throw SkyError(L("Die Websuche ist nicht erreichbar.", "Web search cannot be reached."), .offline)
        }
        guard (r as? HTTPURLResponse)?.statusCode == 200, let j = try? JSON.parse(d) else { throw SkyError(L("Die Websuche hat nicht geantwortet.", "Web search did not answer."), .offline) }
        var out: [Hit] = []
        for a in (j["answers"].array ?? []).prefix(1) {
            if let t = a["answer"].string ?? a.string { out.append(Hit(title: "Answer", url: a["url"].string ?? "", host: "", text: Self.plain(t, 500))) }
        }
        for row in j["results"].array ?? [] where out.count < 6 {
            guard let link = row["url"].string, let u = Self.publicURL(link) else { continue }
            out.append(Hit(title: Self.plain(row["title"].string ?? "", 110), url: u.absoluteString, host: u.host() ?? "", text: Self.plain(row["content"].string ?? "", 380)))
        }
        let found = out
        cache.withLock { m in m[key] = (Date(), found); if m.count > 80 { m = m.filter { Date().timeIntervalSince($0.value.0) < 600 } } }
        return out
    }
    static func plain(_ s: String, _ n: Int) -> String {
        s.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ").clipped(n)
    }
    /// Only ordinary public https hosts. Keeps search results from reaching into the home network.
    static func publicURL(_ s: String) -> URL? {
        guard s.count < 1600, let u = URL(string: s), u.scheme == "https", let h = u.host()?.lowercased(), u.user == nil, u.password == nil, u.port == nil || u.port == 443 else { return nil }
        guard h.contains("."), !h.contains(":"), h.contains(where: \.isLetter) else { return nil }
        for bad in [".local", ".internal", ".ts.net", ".localhost", ".lan", ".home", ".arpa", ".home.arpa"] where h.hasSuffix(bad) { return nil }
        return u
    }
}

public struct ReadPage: Tool {
    let search: WebSearch
    let session: URLSession
    public init(_ s: WebSearch) {
        search = s
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 8
        c.httpCookieStorage = nil
        session = URLSession(configuration: c, delegate: PublicRedirects(), delegateQueue: nil)
    }
    public let name = "read_page"
    public let summary = "Read one page found by web_search when its snippet is not enough."
    public var parameters: JSON { Schema.object(["url": Schema.text()], ["url"]) }
    public func available() async -> Bool { await search.available() }
    public func run(_ a: JSON, _ x: ToolContext) async throws -> ToolOutput {
        guard let s = a["url"].string, let u = WebSearch.publicURL(s), search.known.withLock({ $0.contains(s) }) else {
            throw SkyError("Only pages returned by web_search can be read.", .invalid)
        }
        guard try await Self.resolvesPublicly(u.host() ?? "") else { throw SkyError("Address not allowed.", .invalid) }
        var r = URLRequest(url: u)
        r.setValue("Mozilla/5.0 (Macintosh) OpenSky/\(OpenSky.version)", forHTTPHeaderField: "User-Agent")
        r.setValue("text/html,text/plain", forHTTPHeaderField: "Accept")
        let (bytes, resp) = try await session.bytes(for: r)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200, (http.mimeType ?? "").hasPrefix("text/") else { throw SkyError(L("Die Seite lässt sich nicht lesen.", "The page cannot be read.")) }
        var d = Data()
        d.reserveCapacity(200_000)
        for try await b in bytes { d.append(b); if d.count >= 900_000 { break } }
        let text = Self.extract(String(decoding: d, as: UTF8.self))
        return ToolOutput(text.isEmpty ? "The page has no readable text." : text.clipped(6000), sources: [Source(title: u.host() ?? s, url: s)])
    }
    static func extract(_ html: String) -> String {
        var h = html
        for tag in ["script", "style", "noscript", "svg", "nav", "footer", "header", "form", "template"] {
            h = h.replacingOccurrences(of: "<\(tag)\\b[^>]*>[\\s\\S]*?</\(tag)>", with: " ", options: [.regularExpression, .caseInsensitive])
        }
        h = h.replacingOccurrences(of: "<!--[\\s\\S]*?-->", with: " ", options: .regularExpression)
        if let r = h.range(of: "<(main|article)\\b[\\s\\S]*</\\1>", options: [.regularExpression, .caseInsensitive]), h.distance(from: r.lowerBound, to: r.upperBound) > 600 { h = String(h[r]) }
        return WebSearch.plain(h, 20_000)
    }
    static func resolvesPublicly(_ host: String) async throws -> Bool {
        await Task.detached {
            var hints = addrinfo(), res: UnsafeMutablePointer<addrinfo>?
            hints.ai_socktype = SOCK_STREAM
            guard getaddrinfo(host, "443", &hints, &res) == 0 else { return false }
            defer { freeaddrinfo(res) }
            var p = res, any = false
            while let a = p {
                var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                getnameinfo(a.pointee.ai_addr, a.pointee.ai_addrlen, &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST)
                if isPrivate(String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)) { return false }
                any = true
                p = a.pointee.ai_next
            }
            return any
        }.value
    }
    static func isPrivate(_ ip: String) -> Bool {
        let v4 = ip.hasPrefix("::ffff:") ? String(ip.dropFirst(7)) : ip
        let p = v4.split(separator: ".").compactMap { Int($0) }
        if p.count == 4 {
            return p[0] == 10 || p[0] == 127 || p[0] == 0 || p[0] >= 224 || (p[0] == 172 && (16...31).contains(p[1])) || (p[0] == 192 && p[1] == 168)
                || (p[0] == 169 && p[1] == 254) || (p[0] == 100 && (64...127).contains(p[1]))
        }
        let l = ip.lowercased()
        return l == "::1" || l == "::" || l.hasPrefix("fc") || l.hasPrefix("fd") || l.hasPrefix("fe8") || l.hasPrefix("fe9") || l.hasPrefix("fea") || l.hasPrefix("feb") || l.hasPrefix("ff")
    }
}
private final class PublicRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest q: URLRequest) async -> URLRequest? {
        guard let u = q.url, WebSearch.publicURL(u.absoluteString) != nil, (try? await ReadPage.resolvesPublicly(u.host() ?? "")) == true else { return nil }
        return q
    }
}
