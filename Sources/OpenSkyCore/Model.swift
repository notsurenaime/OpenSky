// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

public struct ToolCall: Sendable, Hashable, Codable {
    public var id: String
    public var name: String
    public var arguments: String
    public init(id: String, name: String, arguments: String) { self.id = id; self.name = name; self.arguments = arguments }
    public var args: JSON { arguments.isEmpty ? [:] : ((try? JSON.parse(arguments)) ?? .null) }
}

public struct Message: Sendable, Hashable {
    public enum Role: String, Sendable { case system, user, assistant, tool }
    public var role: Role
    public var text: String
    public var calls: [ToolCall] = []
    public var callID: String?
    /// data: URL of a picture.
    public var image: String?
    public init(_ role: Role, _ text: String, calls: [ToolCall] = [], callID: String? = nil, image: String? = nil) {
        self.role = role; self.text = text; self.calls = calls; self.callID = callID; self.image = image
    }
    var json: JSON {
        var o: [String: JSON] = ["role": .string(role.rawValue)]
        if let image { o["content"] = [["type": "text", "text": .string(text)], ["type": "image_url", "image_url": ["url": .string(image)]]] }
        else { o["content"] = .string(text) }
        if !calls.isEmpty {
            o["tool_calls"] = .array(calls.map { ["id": .string($0.id), "type": "function",
                                                  "function": ["name": .string($0.name), "arguments": .string($0.arguments)]] })
        }
        if let callID { o["tool_call_id"] = .string(callID) }
        return .object(o)
    }
}

public struct Usage: Sendable, Hashable, Codable {
    public var prompt = 0, cached = 0, completion = 0
    public var cost = 0.0
    public init(prompt: Int = 0, cached: Int = 0, completion: Int = 0, cost: Double = 0) {
        self.prompt = prompt; self.cached = cached; self.completion = completion; self.cost = cost
    }
    public static func + (a: Usage, b: Usage) -> Usage {
        Usage(prompt: a.prompt + b.prompt, cached: a.cached + b.cached, completion: a.completion + b.completion, cost: a.cost + b.cost)
    }
}

public struct Completion: Sendable {
    public var text = ""
    public var calls: [ToolCall] = []
    public var usage = Usage()
    public var firstTokenMs = 0
    public var totalMs = 0
    public init(text: String = "", calls: [ToolCall] = [], usage: Usage = Usage()) { self.text = text; self.calls = calls; self.usage = usage }
}

public protocol ChatModel: Sendable {
    func complete(_ messages: [Message], tools: JSON, onText: (@Sendable (String) -> Void)?) async throws -> Completion
    func warm() async
}

/// Accumulates server-sent events into one completion.
struct StreamAssembler {
    var out = Completion()
    private var partial: [Int: ToolCall] = [:]
    var sawContent = false

    /// Returns text that arrived with this line, if any.
    mutating func line(_ line: String) throws -> String? {
        guard line.hasPrefix("data:") else { return nil }
        let body = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if body == "[DONE]" { return nil }
        guard let d = try? JSON.parse(String(body)) else { return nil }
        if let m = d["error"]["message"].string { throw SkyError(L("Der Modellanbieter meldet: ", "The model provider reports: ") + m.clipped(160), .offline) }
        if d["usage"].object != nil {
            let u = d["usage"]
            out.usage = Usage(prompt: u["prompt_tokens"].int ?? 0, cached: u["prompt_tokens_details"]["cached_tokens"].int ?? 0,
                              completion: u["completion_tokens"].int ?? 0, cost: u["cost"].double ?? 0)
        }
        let delta = d["choices"][0]["delta"]
        for c in delta["tool_calls"].array ?? [] {
            sawContent = true
            let i = c["index"].int ?? partial.count
            var p = partial[i] ?? ToolCall(id: "", name: "", arguments: "")
            if let id = c["id"].string, !id.isEmpty { p.id = id }
            p.name += c["function"]["name"].string ?? ""
            p.arguments += c["function"]["arguments"].string ?? ""
            partial[i] = p
        }
        if let t = delta["content"].string, !t.isEmpty { sawContent = true; out.text += t; return t }
        return nil
    }
    mutating func finish() -> Completion {
        out.calls = partial.sorted { $0.key < $1.key }.map { i, c in
            var c = c
            if c.id.isEmpty { c.id = "call_\(i)" }
            return c
        }.filter { !$0.name.isEmpty }
        return out
    }
}

/// OpenAI-compatible streaming client. One session keeps the TLS connection open between commands.
public final class ChatClient: ChatModel {
    private let session: URLSession
    private let config: @Sendable () -> ModelConfig
    private let key: @Sendable () -> String?

    public init(config: @escaping @Sendable () -> ModelConfig = { Settings.current.model }, key: @escaping @Sendable () -> String?) {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 14
        c.timeoutIntervalForResource = 45
        c.httpMaximumConnectionsPerHost = 4
        c.waitsForConnectivity = false
        c.urlCache = nil
        c.httpCookieStorage = nil
        session = URLSession(configuration: c, delegate: NoRedirect(), delegateQueue: nil)
        self.config = config
        self.key = key
    }

    func request(_ messages: [Message], tools: JSON) throws -> URLRequest {
        let c = config()
        guard let url = URL(string: c.baseURL + "/chat/completions"), let host = url.host() else {
            throw SkyError(L("Die Modelladresse ist ungültig.", "The model address is invalid."), .invalid)
        }
        let local = ["localhost", "127.0.0.1", "::1"].contains(host)
        guard url.scheme == "https" || local else {
            throw SkyError(L("Die Modelladresse muss mit https beginnen.", "The model address must use https."), .invalid)
        }
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let k = key() { r.setValue("Bearer " + k, forHTTPHeaderField: "Authorization") }
        else if !local { throw SkyError(L("Es fehlt noch ein API-Schlüssel. Trag ihn in den Einstellungen ein.", "An API key is missing. Add it in Settings."), .auth) }
        var b: [String: JSON] = ["model": .string(c.model), "stream": true, "temperature": 0, "max_tokens": 700,
                                 "messages": .array(messages.map(\.json)), "stream_options": ["include_usage": true]]
        if let t = tools.array, !t.isEmpty { b["tools"] = tools }
        if host.hasSuffix("openrouter.ai") {
            b["reasoning"] = ["enabled": .bool(c.reasoning)]
            // Never route to a provider that keeps or trains on prompts.
            var route: [String: JSON] = ["data_collection": "deny"]
            // Preferred, not required: a provider can stop serving a model, which would fail every request with 404.
            if !c.providers.isEmpty { route["order"] = .array(c.providers.map { .string($0) }) }
            b["provider"] = .object(route)
        }
        r.httpBody = JSON.object(b).data
        return r
    }

    public func complete(_ messages: [Message], tools: JSON, onText: (@Sendable (String) -> Void)?) async throws -> Completion {
        // Retry only while nothing has been received. A partial answer is never replayed.
        var attempt = 0
        while true {
            let clock = Stopwatch()
            var a = StreamAssembler()
            do {
                let (bytes, response) = try await session.bytes(for: try request(messages, tools: tools))
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 200 else {
                    if [429, 500, 502, 503, 504, 529].contains(status), attempt < 2 { throw Retry() }
                    if status != 401, status != 402, status != 403, status < 429, messages.contains(where: { $0.image != nil }) {
                        throw SkyError(L("Das eingestellte Sprachmodell kann keine Bilder ansehen. Wähle in den Einstellungen eins, das es kann.", "The chosen language model cannot look at pictures. Pick one that can in Settings."), .auth)
                    }
                    throw Self.failure(status)
                }
                var first = 0
                for try await line in bytes.lines {
                    try Task.checkCancellation()
                    if let t = try a.line(line) { onText?(t) }
                    if first == 0, a.sawContent { first = clock.ms }
                }
                var done = a.finish()
                done.firstTokenMs = first
                done.totalMs = clock.ms
                if done.text.isEmpty, done.calls.isEmpty, attempt < 1 { throw Retry() }
                return done
            } catch is CancellationError { throw CancellationError() }
            catch let e as URLError where e.code == .cancelled { throw CancellationError() }
            catch let e as SkyError { throw e }
            catch {
                if a.sawContent || attempt >= 2 {
                    throw SkyError(L("Keine Verbindung zum Sprachmodell. Prüfe das Internet.", "Cannot reach the language model. Check your connection."), .offline)
                }
                attempt += 1
                try await Task.sleep(for: .milliseconds(attempt == 1 ? 80 : 350))
            }
        }
    }
    private struct Retry: Error {}

    static func failure(_ status: Int) -> SkyError {
        switch status {
        case 401, 403: SkyError(L("Der API-Schlüssel wurde abgelehnt.", "The API key was rejected."), .auth)
        case 402: SkyError(L("Das Guthaben beim Modellanbieter ist aufgebraucht.", "Your model provider credit is used up."), .auth)
        case 404: SkyError(L("Dieses Modell ist beim gewählten Anbieter nicht verfügbar.", "This model is not available from the chosen provider."), .invalid)
        case 429: SkyError(L("Der Modellanbieter ist gerade überlastet. Versuch es gleich noch einmal.", "The model provider is busy. Try again in a moment."), .offline)
        default: SkyError(L("Der Modellanbieter meldet Fehler \(status).", "The model provider returned error \(status)."), .offline)
        }
    }

    /// Opens DNS, TCP and TLS ahead of time. Costs nothing and sends no conversation data.
    public func warm() async {
        guard let u = URL(string: config().baseURL + "/models/count") else { return }
        var r = URLRequest(url: u)
        r.httpMethod = "HEAD"
        r.timeoutInterval = 4
        _ = try? await session.data(for: r)
    }
}

/// Credentials must never follow a redirect to another host.
final class NoRedirect: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest q: URLRequest) async -> URLRequest? { nil }
}
