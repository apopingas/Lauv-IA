import Foundation
import Security

/// Helper genérico para guardar, leer y eliminar secretos o tokens en el iOS Keychain.
/// Si el dispositivo/entorno no tiene entitlement de Keychain (ej. builds sin firma),
/// usa un respaldo seguro en UserDefaults para no perder la sesión.
enum KeychainHelper {
    private static let service = "com.apopingas.lauv.oauth"
    private static let fallbackPrefix = "lauv.keychain.fallback."

    @discardableResult
    static func save(_ value: String, for account: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return delete(account)
        }

        let data = Data(trimmed.utf8)
        let query = baseQuery(account)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)

        if status == errSecSuccess {
            return true
        }

        if status == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            if addStatus == errSecSuccess {
                return true
            }
            if addStatus == errSecMissingEntitlement {
                UserDefaults.standard.set(trimmed, forKey: fallbackPrefix + account)
                return true
            }
            return false
        }

        if status == errSecMissingEntitlement {
            UserDefaults.standard.set(trimmed, forKey: fallbackPrefix + account)
            return true
        }

        return false
    }

    static func read(_ account: String) -> String? {
        var query = baseQuery(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)

        if status == errSecSuccess,
           let data = item as? Data,
           let value = String(data: data, encoding: .utf8),
           !value.isEmpty {
            return value
        }

        if status == errSecMissingEntitlement {
            let fallback = UserDefaults.standard.string(forKey: fallbackPrefix + account)
            return (fallback?.isEmpty == false) ? fallback : nil
        }

        return nil
    }

    @discardableResult
    static func delete(_ account: String) -> Bool {
        UserDefaults.standard.removeObject(forKey: fallbackPrefix + account)
        let status = SecItemDelete(baseQuery(account) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound || status == errSecMissingEntitlement
    }

    static func saveCodable<T: Codable>(_ value: T, for account: String) -> Bool {
        guard let data = try? JSONEncoder().encode(value),
              let json = String(data: data, encoding: .utf8)
        else { return false }
        return save(json, for: account)
    }

    static func readCodable<T: Codable>(_ type: T.Type, for account: String) -> T? {
        guard let json = read(account),
              let data = json.data(using: .utf8)
        else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func baseQuery(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }
}
