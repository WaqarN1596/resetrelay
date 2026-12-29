import Foundation
import Security

/// Minimal macOS Keychain helper for storing optional phone-notification tokens securely.
enum KeychainStore {
    static let activeService: String = {
        if let raw = ProcessInfo.processInfo.environment["RESETRELAY_TEST_PROFILE"]?
            .trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            let safe = raw.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
            if !safe.isEmpty {
                return "com.resetradar.app.test.\(safe)"
            }
        }
        return "com.resetradar.app.ntfy"
    }()

    private static var service: String { activeService }

    static func saveToken(_ token: String, account: String = "bearerToken") {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            deleteToken(account: account)
            return
        }
        let data = Data(trimmed.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)

        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(addQuery as CFDictionary, nil)
    }

    static func loadToken(account: String = "bearerToken") -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let token = String(data: data, encoding: .utf8) else {
            return ""
        }
        return token
    }

    static func deleteToken(account: String = "bearerToken") {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}
