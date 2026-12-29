// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import FoundationModels

/// Keeps a prewarmed session of Apple's local model at hand. A cold start costs over a second, a warm one far less.
actor OnDevice {
    static let shared = OnDevice()
    private var ready: [String: LanguageModelSession] = [:]
    func prepare(_ rules: String) {
        guard ready[rules] == nil, SystemLanguageModel.default.availability == .available else { return }
        let s = LanguageModelSession(instructions: rules)
        s.prewarm()
        ready[rules] = s
    }
    func judge(_ rules: String, _ prompt: String) async -> Bool? {
        guard SystemLanguageModel.default.availability == .available else { return nil }
        let s = ready.removeValue(forKey: rules) ?? LanguageModelSession(instructions: rules)
        defer { prepare(rules) }
        // Xcode 27 renamed the parameter. Xcode 26 only knows the old name.
        #if compiler(>=6.4)
        let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 3)
        #else
        let options = GenerationOptions(sampling: .greedy, maximumResponseTokens: 3)
        #endif
        guard let r = try? await s.respond(to: prompt, options: options) else { return nil }
        let w = r.content.lowercased()
        return w.contains("ja") || w.contains("yes") ? true : w.contains("nein") || w.contains("no") ? false : nil
    }
}
