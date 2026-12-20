import Foundation
import Security

public enum KeychainError: Error, LocalizedError, Equatable, Sendable {
    case status(OSStatus, String)

    public var errorDescription: String? {
        switch self {
        case let .status(code, context):
            let message = SecCopyErrorMessageString(code, nil) as String? ?? "Unknown error"
            let trimmed = context.isEmpty ? message : "\(context): \(message)"
            return "\(trimmed) (OSStatus \(code))"
        }
    }
}

/// Minimal generic-password wrapper over the macOS Keychain (login keychain, file-based).
public enum Keychain {
    public static let smbService = "com.syncfoldr.smb"
    public static let sftpService = "com.syncfoldr.sftp"

    public static func smbAccount(_ config: SMBConfig) -> String {
        "\(config.username)@\(config.host)/\(config.share)"
    }

    private static func baseQuery(service: String, account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword as String,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    public static func setPassword(_ password: String, service: String, account: String) throws {
        let data = Data(password.utf8)
        let query = baseQuery(service: service, account: account)
        let attributes: [String: Any] = [kSecValueData as String: data]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return }
        if updateStatus != errSecItemNotFound {
            throw KeychainError.status(updateStatus, "Updating keychain item")
        }

        var addQuery = query
        addQuery[kSecValueData as String] = data
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus != errSecSuccess {
            throw KeychainError.status(addStatus, "Adding keychain item")
        }
    }

    public static func password(service: String, account: String) throws -> String? {
        var query = baseQuery(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        if status != errSecSuccess {
            throw KeychainError.status(status, "Reading keychain item")
        }
        guard let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func deletePassword(service: String, account: String) throws {
        let query = baseQuery(service: service, account: account)
        let status = SecItemDelete(query as CFDictionary)
        if status == errSecSuccess || status == errSecItemNotFound { return }
        throw KeychainError.status(status, "Deleting keychain item")
    }
}
