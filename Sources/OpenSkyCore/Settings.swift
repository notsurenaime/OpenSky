// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Synchronization

/// How to reach one MCP server.
public struct ServerConfig: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String?
    public var command: String?
    public var args: [String]?
    public var env: [String: String]?
    public var url: String?
    /// Name of a keychain entry holding request headers as JSON. Secrets never live in this file.
    public var headersSecret: String?
    /// Name of a keychain entry with extra environment variables as JSON.
    public var envSecret: String?
    /// Name of a keychain entry with arguments or an address that contain credentials.
    public var launchSecret: String?
    public var enabled: Bool?
    /// Optional role that unlocks a fast built-in tool: "music" (NotchMusic) or "video" (Popover).
    public var role: String?
    public init(id: String, title: String? = nil, command: String? = nil, args: [String]? = nil, env: [String: String]? = nil,
                url: String? = nil, headersSecret: String? = nil, envSecret: String? = nil, enabled: Bool? = nil, role: String? = nil) {
        self.id = id; self.title = title; self.command = command; self.args = args; self.env = env
        self.url = url; self.headersSecret = headersSecret; self.envSecret = envSecret; self.enabled = enabled; self.role = role
    }
    public var isEnabled: Bool { enabled ?? true }
    public var name: String { title ?? id }
}

public struct ModelConfig: Codable, Sendable, Hashable {
    /// Any OpenAI-compatible endpoint works, including a local one.
    public var baseURL = "https://openrouter.ai/api/v1"
    public var model = "deepseek/deepseek-v4.1-flash-1214"
    /// OpenRouter providers to try first. Empty lets OpenRouter choose.
    public var providers: [String] = []
    public var reasoning = false
    public init() {}
    /// A partial block keeps what it says. It must never fall back to another provider as a whole.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self), d = ModelConfig()
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? d.baseURL
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? d.model
        providers = try c.decodeIfPresent([String].self, forKey: .providers) ?? (baseURL == d.baseURL ? d.providers : [])
        reasoning = try c.decodeIfPresent(Bool.self, forKey: .reasoning) ?? d.reasoning
    }
}

public struct SettingsFile: Codable, Sendable, Equatable {
    public var language: Language = .system
    public var model = ModelConfig()
    /// Optional command that prints the API key, for password managers. Example: ["/usr/local/bin/op", "read", "op://…"].
    public var apiKeyCommand: [String] = []
    public var servers: [ServerConfig] = []
    public var homeAssistantURL: String = ""
    public var searchURL: String = ""
    public var wakeWords: [String] = ["OpenSky", "Sky"]
    public var wakeEnabled = true
    public var continuous = false
    public var speakReplies = false
    /// Unique id of the input device. Empty means automatic.
    public var microphone: String = ""
    public var showWhenIdle = true
    public var planCache = true
    public var journal = false
    public var lifeEnabled = false, notifyJobs = false, notifyBudget = false, notifyMeetings = false, saveJobs = false
    /// A test the person started runs until then, in seconds since 1970.
    public var testUntil = 0.0
    /// Pictures go to the language model when a request needs them.
    public var pictures = true
    public var monthlyLimitUSD: Double = 2
    public var instructions: String = ""
    public init() {}

    // Tolerate files written by older or newer versions.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SettingsFile()
        func get<T: Decodable>(_ k: CodingKeys, _ fallback: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? fallback }
        language = get(.language, d.language); model = get(.model, d.model); servers = get(.servers, d.servers)
        homeAssistantURL = get(.homeAssistantURL, d.homeAssistantURL); searchURL = get(.searchURL, d.searchURL)
        wakeWords = get(.wakeWords, d.wakeWords); wakeEnabled = get(.wakeEnabled, d.wakeEnabled)
        continuous = get(.continuous, d.continuous); speakReplies = get(.speakReplies, d.speakReplies); microphone = get(.microphone, d.microphone)
        showWhenIdle = get(.showWhenIdle, d.showWhenIdle); planCache = get(.planCache, d.planCache)
        lifeEnabled = get(.lifeEnabled,false); notifyJobs = get(.notifyJobs,false); notifyBudget = get(.notifyBudget,false); notifyMeetings = get(.notifyMeetings,false); saveJobs = get(.saveJobs,false)
        journal = get(.journal, d.journal); pictures = get(.pictures, d.pictures); testUntil = get(.testUntil, d.testUntil); monthlyLimitUSD = get(.monthlyLimitUSD, d.monthlyLimitUSD)
        instructions = get(.instructions, d.instructions); apiKeyCommand = get(.apiKeyCommand, d.apiKeyCommand)
    }
}

public enum Settings {
    public static let url = Paths.support.appendingPathComponent("settings.json")
    private static let store = Mutex<SettingsFile>(load())
    private static func load() -> SettingsFile {
        guard let d = try? Data(contentsOf: url) else { return SettingsFile() }
        if let s = try? JSONDecoder().decode(SettingsFile.self, from: d) { return s }
        // Never overwrite a file we could not read.
        try? FileManager.default.copyItem(at: url, to: url.appendingPathExtension("unreadable"))
        return SettingsFile()
    }
    public static var current: SettingsFile { store.withLock { $0 } }
    public static var language: Language { store.withLock { $0.language } }
    @discardableResult
    public static func update(_ change: (inout SettingsFile) -> Void) -> SettingsFile {
        let (new, dirty) = store.withLock { s -> (SettingsFile, Bool) in
            let old = s
            change(&s)
            return (s, s != old)
        }
        if dirty {
            let e = JSONEncoder()
            e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            if let d = try? e.encode(new) { try? Paths.write(d, to: url) }
        }
        return new
    }
}
