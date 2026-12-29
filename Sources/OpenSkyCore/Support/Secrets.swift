// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Security

/// Secrets live in the login keychain only. They are never logged and never written to settings.
public enum Secrets {
    public static let openRouter = "openrouter"
    public static let homeAssistant = "home-assistant"
    static let service = "OpenSky"

    public static func read(_ account: String) -> String? {
        let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account,
                                  kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    /// The model key, from the environment, the configured command or the keychain, in that order.
    public static func modelKey() -> String? {
        if let k = ProcessInfo.processInfo.environment["OPENROUTER_API_KEY"], !k.isEmpty { return k }
        let cmd = Settings.current.apiKeyCommand
        if let tool = cmd.first, tool.hasPrefix("/") {
            let p = Process(), out = Pipe()
            p.executableURL = URL(fileURLWithPath: tool)
            p.arguments = Array(cmd.dropFirst())
            p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
            if (try? p.run()) != nil {
                let d = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                let k = String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if p.terminationStatus == 0, !k.isEmpty { return k }
            }
        }
        return read(openRouter)
    }
    public static func write(_ value: String, _ account: String) throws {
        let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
        let data = Data(value.utf8)
        var status = SecItemUpdate(q as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = q
            add[kSecValueData] = data
            add[kSecAttrLabel] = "OpenSky · \(account)"
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw SkyError(L("Der Schlüsselbund hat den Eintrag abgelehnt (\(status)).", "The keychain rejected the entry (\(status))."), .auth)
        }
    }
    public static func delete(_ account: String) {
        SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account] as CFDictionary)
    }
}
