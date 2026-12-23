import Foundation
import Security

/// Keeps the Frigate password in this device's Keychain.
struct PasswordStore: Sendable {
    var service = "ca.brightharbour.spyglass.password"

    struct KeychainError: LocalizedError {
        let status: OSStatus
        var errorDescription: String? { "Couldn't save the password (Keychain error \(status))." }
    }

    private func query(_ account: String) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
    }

    func password(for account: String) -> String? {
        var query = query(account)
        query[kSecReturnData] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data
        else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    func set(_ password: String?, for account: String) throws {
        SecItemDelete(query(account) as CFDictionary)
        guard let password else { return }
        var item = query(account)
        item[kSecValueData] = Data(password.utf8)
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }
}
