// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import FoundationModels

/// Keeps a prewarmed session of Apple's local model at hand. A cold start costs over a second, a warm one far less.
actor OnDevice {
    static let shared = OnDevice()
    private var ready: (String, LanguageModelSession)?
    func prepare(_ rules: String) {
        guard ready == nil, SystemLanguageModel.default.availability == .available else { return }
        let s = LanguageModelSession(instructions: rules)
        s.prewarm()
        ready = (rules, s)
    }
    func judge(_ rules: String, _ prompt: String) async -> Bool? {
        guard SystemLanguageModel.default.availability == .available else { return nil }
        let s = ready?.0 == rules ? ready!.1 : LanguageModelSession(instructions: rules)
        ready = nil
        defer { prepare(rules) }
        guard let r = try? await s.respond(to: prompt, options: GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 3)) else { return nil }
        let w = r.content.lowercased()
        return w.contains("ja") || w.contains("yes") ? true : w.contains("nein") || w.contains("no") ? false : nil
    }
}
