import Foundation
import Security

public enum KeychainStore {
    public static let defaultService = "com.speaktotext.mac.openai"
    public static let defaultAccount = "apiKey"
    public static let defaultASRAccount = "asrApiKey"

    public static func loadASRAPIKey() -> String {
        loadAPIKey(service: defaultService, account: defaultASRAccount)
    }

    @discardableResult
    public static func saveASRAPIKey(_ key: String) -> Bool {
        saveAPIKey(key, service: defaultService, account: defaultASRAccount)
    }

    @discardableResult
    public static func deleteASRAPIKey() -> Bool {
        deleteAPIKey(service: defaultService, account: defaultASRAccount)
    }

    public static func loadAPIKey(
        service: String = defaultService,
        account: String = defaultAccount
    ) -> String {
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
              let value = String(data: data, encoding: .utf8) else {
            return ""
        }
        return value
    }

    @discardableResult
    public static func saveAPIKey(
        _ key: String,
        service: String = defaultService,
        account: String = defaultAccount
    ) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return deleteAPIKey(service: service, account: account)
        }

        guard let data = trimmed.data(using: .utf8) else { return false }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        let attributesToUpdate: [String: Any] = [
            kSecValueData as String: data
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributesToUpdate as CFDictionary)
        if updateStatus == errSecSuccess {
            return true
        }

        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            return addStatus == errSecSuccess
        }

        return false
    }

    @discardableResult
    public static func deleteAPIKey(
        service: String = defaultService,
        account: String = defaultAccount
    ) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
